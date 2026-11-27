#!/usr/bin/env node
import readline from "node:readline";
import { appendFileSync } from "node:fs";

if (process.argv.includes("--check-bridge-env") && "ACPR_BRIDGE_TOKEN" in process.env) {
  throw new Error("Bridge control credentials reached the fake adapter");
}

const mode = process.env.FAKE_AGENT_MODE || "echo";
const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });

function send(obj) {
  process.stdout.write(JSON.stringify(obj) + "\n");
}

let sessionCounter = 0;
const sessions = new Map();
const canResume = process.argv.includes("--resume");
const closeLog = process.argv[process.argv.indexOf("--resume") + 1];
const largeModel = process.argv.includes("--alias") ? "fake-large[preview]" : "fake-large";

function effortOption(value) {
  return {
    id: "reasoning_effort",
    name: "Reasoning effort",
    type: "select",
    currentValue: value,
    options: [{ value: "low", name: "Low" }, { value: "high", name: "High" }]
  };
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

  if (method === "initialize") {
    send({
      jsonrpc: "2.0",
      id,
      result: {
        protocolVersion: params?.protocolVersion ?? 1,
        agentCapabilities: { loadSession: canResume, sessionCapabilities: canResume ? { close: {} } : undefined },
        agentInfo: { name: "acpr-fake-agent", version: "0.1.0" },
        authMethods: []
      }
    });
    return;
  }

  if (method === "session/new" || (method === "session/load" && canResume)) {
    const sessionId = method === "session/load" ? params.sessionId : `fake-session-${++sessionCounter}`;
    if (method === "session/load") appendFileSync(closeLog, `load ${sessionId}\n`);
    sessions.set(sessionId, { model: "fake-fast", effort: "low" });
    send({
      jsonrpc: "2.0",
      id,
      result: {
        sessionId,
        models: process.argv.includes("--models") ? {
          currentModelId: "fake-fast",
          availableModels: [
            { modelId: "fake-fast", name: "Fast" },
            { modelId: largeModel, name: "Large" }
          ]
        } : undefined,
        configOptions: process.argv.includes("--effort") ? [effortOption("low")] : undefined
      }
    });
    return;
  }

  if (method === "session/set_model" && process.argv.includes("--models")) {
    const session = sessions.get(params.sessionId);
    session.model = params.modelId;
    session.effort = "low";
    send({ jsonrpc: "2.0", id, result: {} });
    return;
  }

  if (method === "session/close" && canResume) {
    appendFileSync(closeLog, `close ${params.sessionId}\n`);
    sessions.delete(params.sessionId);
    send({ jsonrpc: "2.0", id, result: {} });
    return;
  }

  if (method === "session/set_config_option" && process.argv.includes("--effort") &&
      params.configId === "reasoning_effort") {
    sessions.get(params.sessionId).effort = params.value;
    send({ jsonrpc: "2.0", id, result: { configOptions: [effortOption(params.value)] } });
    return;
  }

  if (method === "session/prompt") {
    const sessionId = params?.sessionId || "fake-session-1";
    const promptBlocks = Array.isArray(params?.prompt) ? params.prompt : [];
    const promptText = promptBlocks
      .filter((b) => b && b.type === "text" && typeof b.text === "string")
      .map((b) => b.text)
      .join("\n");
    const session = sessions.get(sessionId);
    const settings = [];
    if (sessionId === "borrowed-session") settings.push("resumed");
    if (process.argv.includes("--models")) settings.push(session.model);
    if (process.argv.includes("--effort")) settings.push(session.effort);
    const prefix = settings.length ? `Echo (${settings.join(", ")}):` : "Echo:";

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
          content: { type: "text", text: `${prefix} ${promptText}` }
        }
      }
    });

    const usage = { inputTokens: 11, outputTokens: 7, totalTokens: 18, cachedReadTokens: 3 };
    if (process.argv.includes("--usage") && promptText === "usage update") {
      send({
        jsonrpc: "2.0",
        method: "session/update",
        params: { sessionId, update: { sessionUpdate: "usage_update", used: 18, size: 1000, _meta: { usage } } }
      });
    }
    send({
      jsonrpc: "2.0",
      id,
      result: { stopReason: "end_turn", usage: process.argv.includes("--usage") && promptText === "final usage"
        ? usage : undefined }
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
