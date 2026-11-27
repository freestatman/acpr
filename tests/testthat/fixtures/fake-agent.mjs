#!/usr/bin/env node
import readline from "node:readline";
import { appendFileSync, existsSync } from "node:fs";
import { randomUUID } from "node:crypto";

if (process.argv.includes("--check-bridge-env") && "ACPR_BRIDGE_TOKEN" in process.env) {
  throw new Error("Bridge control credentials reached the fake adapter");
}

const profileIndex = process.argv.indexOf("--check-profile-env");
if (profileIndex >= 0) {
  const [directoryKey, directory, ...forbidden] = process.argv.slice(profileIndex + 1);
  if (process.env[directoryKey] !== directory || forbidden.some((name) => name in process.env)) {
    throw new Error("The fake adapter did not receive an isolated profile");
  }
}

const startupIndex = process.argv.indexOf("--log-startup");
if (startupIndex >= 0) appendFileSync(process.argv[startupIndex + 1], "started\n");

const mode = process.env.FAKE_AGENT_MODE || "echo";
const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });

function send(obj) {
  process.stdout.write(JSON.stringify(obj) + "\n");
}

const sessions = new Map();
const canResume = process.argv.includes("--resume");
const logIndex = process.argv.findIndex((arg) => arg === "--resume" || arg === "--log-prompts");
const eventLog = logIndex < 0 ? null : process.argv[logIndex + 1];
const completionIndex = process.argv.indexOf("--complete-turn-on");
const completionFile = completionIndex < 0 ? null : process.argv[completionIndex + 1];
const closeIndex = process.argv.indexOf("--complete-close-on");
const closeFile = closeIndex < 0 ? null : process.argv[closeIndex + 1];
const largeModel = process.argv.includes("--alias") ? "fake-large[preview]" : "fake-large";
const effortId = process.argv.includes("--thought-level") ? "effort" : "reasoning_effort";

function logEvent(event, sessionId, prompt) {
  if (eventLog) appendFileSync(eventLog, JSON.stringify({ event, sessionId, prompt }) + "\n");
}

async function waitForFile(file) {
  const deadline = Date.now() + 10000;
  while (!existsSync(file) && Date.now() < deadline) {
    await new Promise((resolve) => setTimeout(resolve, 25));
  }
}

function effortOption(value) {
  return {
    id: effortId,
    category: effortId === "effort" ? "thought_level" : undefined,
    name: "Reasoning effort",
    type: "select",
    currentValue: value,
    options: [{ value: "low", name: "Low" }, { value: "high", name: "High" }]
  };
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
        agentCapabilities: { loadSession: canResume, sessionCapabilities: canResume ? { close: {} } : undefined },
        agentInfo: { name: "acpr-fake-agent", version: "0.1.0" },
        authMethods: []
      }
    });
    return;
  }

  if (method === "session/new" || (method === "session/load" && canResume)) {
    const isLoad = method === "session/load";
    const sessionId = isLoad ? params.sessionId : randomUUID();
    logEvent(isLoad ? "load" : "new", sessionId);
    sessions.set(sessionId, { model: "fake-fast", effort: "low", history: isLoad ? ["native seed"] : [] });
    send({
      jsonrpc: "2.0",
      id,
      result: {
        sessionId,
        models: process.argv.includes("--models") ? {
          currentModelId: process.argv.includes("--hidden-default") ? "fake-hidden-default" : "fake-fast",
          availableModels: [
            { modelId: "fake-fast", name: "Fast" },
            { modelId: largeModel, name: "Large" },
            ...(process.argv.includes("--agent-model-id") ? [{ modelId: "custom", name: "Custom" }] : [])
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
    if (closeFile && sessions.get(params.sessionId)?.history[0] === "first") {
      await waitForFile(closeFile);
    }
    logEvent("close", params.sessionId);
    sessions.delete(params.sessionId);
    send({ jsonrpc: "2.0", id, result: {} });
    return;
  }

  if (method === "session/set_config_option" && process.argv.includes("--effort") &&
      params.configId === effortId) {
    sessions.get(params.sessionId).effort = params.value;
    send({ jsonrpc: "2.0", id, result: { configOptions: [effortOption(params.value)] } });
    return;
  }

  if (method === "session/prompt") {
    const sessionId = params.sessionId;
    const promptBlocks = Array.isArray(params?.prompt) ? params.prompt : [];
    const promptText = promptBlocks
      .filter((b) => b && b.type === "text" && typeof b.text === "string")
      .map((b) => b.text)
      .join("\n");
    const session = sessions.get(sessionId);
    logEvent("prompt", sessionId, promptText);
    const settings = [];
    if (sessionId === "borrowed-session") settings.push("resumed");
    if (process.argv.includes("--models")) settings.push(session.model);
    if (process.argv.includes("--effort")) settings.push(session.effort);
    const prefix = settings.length ? `Echo (${settings.join(", ")}):` : "Echo:";
    const reply = promptText === "recall" ? session.history.join(" | ") : `${prefix} ${promptText}`;
    session.history.push(promptText);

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

    if (promptText.endsWith("fail fork") || promptText === "fail borrowed stream") {
      send({ jsonrpc: "2.0", id, error: { code: -32000, message: "Fake prompt rejected after submission" } });
      return;
    }

    send({
      jsonrpc: "2.0",
      method: "session/update",
      params: {
        sessionId,
        update: {
          sessionUpdate: "agent_message_chunk",
          content: { type: "text", text: reply }
        }
      }
    });

    const usage = { inputTokens: 20, outputTokens: 7, cachedReadTokens: 1000, cachedWriteTokens: 80 };
    if (process.argv.includes("--usage") && promptText === "usage update") {
      const inclusive = { inputTokens: 14183, outputTokens: 47, cachedReadTokens: 6656, totalTokens: 14230 };
      send({
        jsonrpc: "2.0",
        method: "session/update",
        params: { sessionId, update: { sessionUpdate: "usage_update", used: 18, size: 1000, _meta: { usage: inclusive } } }
      });
    }
    if (process.argv.includes("--usage") && promptText === "codex stream usage") {
      const streamed = { inputTokens: 30, cachedReadTokens: 20, outputTokens: 9, thoughtTokens: 1, totalTokens: 60 };
      send({
        jsonrpc: "2.0",
        method: "session/update",
        params: { sessionId, update: { sessionUpdate: "usage_update", used: 60, size: 1000, _meta: { usage: streamed } } }
      });
    }
    let finalUsage;
    if (process.argv.includes("--usage")) {
      if (promptText === "final usage") finalUsage = { ...usage, totalTokens: 1107 };
      if (promptText === "ambiguous usage") finalUsage = usage;
      if (promptText === "codex usage") {
        finalUsage = { inputTokens: 1500, cachedReadTokens: 500, outputTokens: 450, thoughtTokens: 50, totalTokens: 2500 };
      }
    }
    if (completionFile && promptText.endsWith("slow divergent turn")) {
      await waitForFile(completionFile);
    }
    send({
      jsonrpc: "2.0",
      id,
      result: { stopReason: "end_turn", usage: finalUsage }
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
