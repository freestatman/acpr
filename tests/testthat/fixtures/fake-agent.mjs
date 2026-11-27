#!/usr/bin/env node
import { randomUUID } from "node:crypto";
import readline from "node:readline";

const mode = process.env.FAKE_AGENT_MODE || "echo";
const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });

function send(obj) {
  process.stdout.write(JSON.stringify(obj) + "\n");
}

let clientCapabilities;
let permissionPrompt;
const sessionModels = new Map();

function finishPrompt(id, sessionId, text) {
  send({
    jsonrpc: "2.0",
    method: "session/update",
    params: {
      sessionId,
      update: {
        sessionUpdate: "agent_message_chunk",
        content: { type: "text", text }
      }
    }
  });
  send({ jsonrpc: "2.0", id, result: { stopReason: "end_turn" } });
}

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

  if (!method && id === "fake-read-permission" && permissionPrompt) {
    const { promptId, sessionId } = permissionPrompt;
    permissionPrompt = null;
    finishPrompt(promptId, sessionId, JSON.stringify({
      clientCapabilities,
      outcome: msg.result?.outcome
    }));
    return;
  }

  if (method === "initialize") {
    clientCapabilities = params?.clientCapabilities;
    send({
      jsonrpc: "2.0",
      id,
      result: {
        protocolVersion: params?.protocolVersion ?? 1,
        agentCapabilities: { loadSession: mode === "session" },
        agentInfo: { name: "acpr-fake-agent", version: "0.1.0" },
        authMethods: []
      }
    });
    return;
  }

  if (method === "session/new" || method === "session/load") {
    const sessionId = method === "session/load" ? params.sessionId : randomUUID();
    sessionModels.set(sessionId, "default");
    send({
      jsonrpc: "2.0",
      id,
      result: {
        sessionId,
        models: {
          currentModelId: "default",
          availableModels: ["default", "model-a", "model-b"].map(modelId => ({ modelId, name: modelId }))
        }
      }
    });
    return;
  }

  if (method === "session/set_model") {
    sessionModels.set(params.sessionId, params.modelId);
    send({ jsonrpc: "2.0", id, result: {} });
    return;
  }

  if (method === "session/prompt") {
    const sessionId = params.sessionId;
    const promptBlocks = Array.isArray(params?.prompt) ? params.prompt : [];
    const promptText = promptBlocks
      .filter((b) => b && b.type === "text" && typeof b.text === "string")
      .map((b) => b.text)
      .join("\n");

    if (mode === "error" || (mode === "session" && promptText.endsWith("Fail this turn"))) {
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

    if (mode === "permission") {
      permissionPrompt = { promptId: id, sessionId };
      send({
        jsonrpc: "2.0",
        id: "fake-read-permission",
        method: "session/request_permission",
        params: {
          sessionId,
          toolCall: { toolCallId: "read", title: "Read a file", kind: "read" },
          options: [
            { optionId: "allow", name: "Allow", kind: "allow_once" },
            { optionId: "deny", name: "Deny", kind: "reject_once" }
          ]
        }
      });
      return;
    }

    if (mode === "hold-turn") return;

    const answer = mode === "session"
      ? JSON.stringify({ sessionId, prompt: promptText, model: sessionModels.get(sessionId) })
      : `Echo: ${promptText}`;
    if (mode === "slow-echo") {
      setTimeout(() => finishPrompt(id, sessionId, answer), 300);
    } else {
      finishPrompt(id, sessionId, answer);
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
