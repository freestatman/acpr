#!/usr/bin/env node
import readline from "node:readline";

const mode = process.env.FAKE_AGENT_MODE || "echo";
const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });

function send(obj) {
  process.stdout.write(JSON.stringify(obj) + "\n");
}

let sessionCounter = 0;

rl.on("line", (line) => {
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
    sessionCounter += 1;
    send({
      jsonrpc: "2.0",
      id,
      result: {
        sessionId: `fake-session-${sessionCounter}`,
        models: process.argv.includes("--models") ? {
          currentModelId: "fake-fast",
          availableModels: [
            { modelId: "fake-fast", name: "Fast" },
            { modelId: "fake-large", name: "Large" }
          ]
        } : undefined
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

    send({
      jsonrpc: "2.0",
      method: "session/update",
      params: {
        sessionId,
        update: {
          sessionUpdate: "agent_message_chunk",
          content: { type: "text", text: `Echo: ${promptText}` }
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
