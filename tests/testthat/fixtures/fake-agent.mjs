#!/usr/bin/env node
import { spawn } from "node:child_process";
import readline from "node:readline";

const mode = process.env.FAKE_AGENT_MODE || "echo";
const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });

function send(obj) {
  process.stdout.write(JSON.stringify(obj) + "\n");
}

let sessionCounter = 0;
const sessionModels = new Map();

let toolServer;
async function callRTool() {
  if (!toolServer) return "No MCP server";
  const child = spawn(toolServer.command, toolServer.args, {
    env: { ...process.env, ...Object.fromEntries(toolServer.env.map(e => [e.name, e.value])) }
  });
  const responses = readline.createInterface({ input: child.stdout })[Symbol.asyncIterator]();
  async function rpc(id, method, params) {
    child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n");
    const message = JSON.parse((await responses.next()).value);
    if (message.error) throw new Error(message.error.message);
    return message.result;
  }
  try {
    await rpc(1, "initialize", {});
    const { tools } = await rpc(2, "tools/list", {});
    const tool = tools.find(t => t.name === "double_it");
    if (!tool?.inputSchema.properties.x) return "Missing x schema";
    const result = await rpc(3, "tools/call", { name: tool.name, arguments: { x: 21 } });
    return "Tool returned " + result.content[0].text;
  } finally {
    child.kill();
  }
}

rl.on("line", async (line) => {
  const trimmed = line.trim();
  if (!trimmed) return;

  let msg;
  try {
    msg = JSON.parse(trimmed);
  } catch {
    return;
  }

  const { id, method, params } = msg;

  if (method === "initialize") {
    send({
      jsonrpc: "2.0",
      id,
      result: {
        protocolVersion: params?.protocolVersion ?? 1,
        agentCapabilities: { loadSession: false },
        agentInfo: { name: "acpr-fake-agent", version: "0.1.0" },
        authMethods: []
      }
    });
    return;
  }

  if (method === "session/new") {
    toolServer = params.mcpServers?.find(s => s.name === "ellmer");
    sessionCounter += 1;
    send({
      jsonrpc: "2.0",
      id,
      result: {
        sessionId: `fake-session-${sessionCounter}`,
        configOptions: [
          {
            id: "model",
            name: "Model",
            category: "model",
            type: "select",
            currentValue: "default-model",
            options: [
              { value: "default-model", name: "Default Model" },
              { value: "custom-model-v1", name: "Custom Model v1" }
            ]
          }
        ]
      }
    });
    return;
  }

  if (method === "session/prompt") {
    const sessionId = params?.sessionId || "fake-session-1";
    const promptBlocks = Array.isArray(params?.prompt) ? params.prompt : [];
    const promptText = promptBlocks
      .filter((b) => b && b.type === "text" && typeof b.text === "string")
      .map((b) => b.text)
      .join("\n");

    if (mode === "error") {
      send({
        jsonrpc: "2.0",
        id,
        error: { code: -32000, message: "Simulated fake agent error" }
      });
      return;
    }

    send({
      jsonrpc: "2.0",
      method: "session/update",
      params: {
        sessionId,
        update: {
          sessionUpdate: "agent_thought_chunk",
          content: { type: "text", text: "Considering prompt." }
        }
      }
    });

    const activeModel = sessionModels.get(sessionId);
    const replyText = promptText.endsWith("Call the double_it R tool with x = 21 and report the result.")
      ? await callRTool().catch(e => e.message)
      : activeModel
      ? `Echo [${activeModel}]: ${promptText}`
      : `Echo: ${promptText}`;

    send({
      jsonrpc: "2.0",
      method: "session/update",
      params: {
        sessionId,
        update: {
          sessionUpdate: "agent_message_chunk",
          content: { type: "text", text: replyText }
        }
      }
    });

    send({
      jsonrpc: "2.0",
      id,
      result: { stopReason: "end_turn" }
    });
    return;
  }

  if (method === "session/set_model") {
    const sessionId = params?.sessionId || "fake-session-1";
    const modelId = params?.modelId || params?.model || "";
    if (modelId) {
      sessionModels.set(sessionId, modelId);
    }
    if (id !== undefined) {
      send({ jsonrpc: "2.0", id, result: {} });
    }
    return;
  }

  if (method === "session/set_config_option") {
    const sessionId = params?.sessionId || "fake-session-1";
    if (params?.configId === "model" && params?.value) {
      sessionModels.set(sessionId, params.value);
    }
    if (id !== undefined) {
      send({ jsonrpc: "2.0", id, result: { configOptions: [] } });
    }
    return;
  }

  if (method === "session/cancel") {
    if (id !== undefined) {
      send({ jsonrpc: "2.0", id, result: {} });
    }
    return;
  }

  if (id !== undefined) {
    send({
      jsonrpc: "2.0",
      id,
      error: { code: -32601, message: `Method not found: ${method}` }
    });
  }
});
