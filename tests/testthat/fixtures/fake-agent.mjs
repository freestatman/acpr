#!/usr/bin/env node
import { randomUUID } from "node:crypto";
import { appendFileSync, existsSync, readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
import path from "node:path";
import readline from "node:readline";

const mode = process.env.FAKE_AGENT_MODE || "echo";
const configModel = mode === "ended-session" || mode === "evicted-session";
const changesModelOnLoad = mode === "model-reload";
const reportsSession = configModel || [
  "session", "local-session", "missing-session", "shared-session", "ambiguous-session", "gated-model",
  "model-reload", "stalled-retirement"
].includes(mode);
const canCloseSession = configModel || mode === "shared-session" || mode === "stalled-retirement";
const models = ["default", "model-a", "model-b"];
if (process.env.ACPR_BRIDGE_TOKEN) models.push("control-token-present");
const initialModel = changesModelOnLoad || mode === "gated-model" ? "model-a" : "default";
const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });

function send(obj) {
  process.stdout.write(JSON.stringify(obj) + "\n");
}

let clientCapabilities;
let permissionPrompt;
const sessionModels = new Map();
const sessionPrompts = new Map();
const failNextLoad = path.join(process.cwd(), "fail-next-load");
const closedSession = path.join(process.cwd(), "closed-session");
let invalidSessionId;
const gatedSetup = mode === "gated-new" || mode === "gated-model";

function modelOptions(currentValue) {
  return [{
    id: "model", name: "Model", category: "model", type: "select", currentValue,
    options: models.map(value => ({ value, name: value }))
  }];
}

if (mode === "missing-session" || mode === "local-session") {
  appendFileSync(path.join(process.cwd(), "agent-starts"), "started\n");
}

if (mode === "hold-turn") {
  process.on("SIGTERM", () => {});
  setInterval(() => {}, 1000);
}

function sendPromptChunk(sessionId, text) {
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
}

function finishPrompt(id, sessionId, text) {
  sendPromptChunk(sessionId, text);
  send({ jsonrpc: "2.0", id, result: { stopReason: "end_turn" } });
}

function afterRelease(name, action) {
  const marker = path.join(process.cwd(), name);
  const stopWaiting = () => clearInterval(timer);
  const timer = setInterval(() => {
    if (!existsSync(marker)) return;
    stopWaiting();
    rl.removeListener("close", stopWaiting);
    action();
  }, 20);
  rl.once("close", stopWaiting);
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
        agentCapabilities: {
          loadSession: reportsSession && mode !== "local-session",
          ...(canCloseSession && { sessionCapabilities: { close: {} } })
        },
        agentInfo: { name: "acpr-fake-agent", version: "0.1.0" },
        authMethods: []
      }
    });
    return;
  }

  if (method === "session/new" || method === "session/load") {
    if (method === "session/load" && !changesModelOnLoad && existsSync(failNextLoad)) {
      let error = { code: -32000, message: "Simulated failure while reloading" };
      if (mode === "missing-session") {
        error = { code: -32002, message: `Session "${params.sessionId}" not found` };
      } else if (mode === "ambiguous-session") {
        error = {
          code: -32002, message: `Resource not found: ${params.sessionId}`,
          data: { uri: params.sessionId }
        };
      }
      if (mode !== "missing-session") unlinkSync(failNextLoad);
      send({ jsonrpc: "2.0", id, error });
      return;
    }
    const sessionId = method === "session/load" ? params.sessionId : randomUUID();
    const currentModel = method === "session/load" && changesModelOnLoad ? "model-b" : initialModel;
    sessionPrompts.set(sessionId, params._meta?.systemPrompt ?? null);
    sessionModels.set(sessionId, currentModel);
    const finishSetup = () => send({
      jsonrpc: "2.0",
      id,
      result: {
        sessionId,
        ...(configModel ? { configOptions: modelOptions(currentModel) } : {
          models: {
            currentModelId: currentModel,
            availableModels: models.map(modelId => ({ modelId, name: modelId }))
          }
        })
      }
    });
    if (mode === "gated-new") {
      writeFileSync(path.join(process.cwd(), "setup-held"), "");
      afterRelease("release-setup", finishSetup);
    } else {
      finishSetup();
    }
    return;
  }

  if (method === "session/close" && canCloseSession) {
    if (mode === "stalled-retirement") {
      writeFileSync(path.join(process.cwd(), "retirement-held"), JSON.stringify({
        sessionId: params.sessionId, pid: process.pid
      }));
      return;
    }
    writeFileSync(closedSession, params.sessionId);
    send({ jsonrpc: "2.0", id, result: {} });
    return;
  }

  if (method === "session/set_config_option" && configModel) {
    if (params.sessionId === invalidSessionId) {
      const error = mode === "ended-session"
        ? { code: -32603, message: "Internal error: The Claude Agent session has ended. Please start a new session." }
        : { code: -32603, message: "Internal error", data: { details: "Session not found" } };
      send({ jsonrpc: "2.0", id, error });
      return;
    }
    sessionModels.set(params.sessionId, params.value);
    send({ jsonrpc: "2.0", id, result: { configOptions: modelOptions(params.value) } });
    return;
  }

  if (method === "session/set_model") {
    if (params.sessionId === invalidSessionId) {
      send({
        jsonrpc: "2.0", id,
        error: { code: -32002, message: `Session "${params.sessionId}" not found` }
      });
      return;
    }
    sessionModels.set(params.sessionId, params.modelId);
    const finishSetup = () => send({ jsonrpc: "2.0", id, result: {} });
    if (mode === "gated-model") {
      writeFileSync(path.join(process.cwd(), "setup-held"), "");
      afterRelease("release-setup", finishSetup);
    } else {
      finishSetup();
    }
    return;
  }

  if (method === "session/prompt") {
    const sessionId = params.sessionId;
    if (mode === "shared-session" && existsSync(closedSession) &&
        readFileSync(closedSession, "utf8") === sessionId) {
      send({ jsonrpc: "2.0", id, error: { code: -32002, message: "Session already closed" } });
      return;
    }
    const promptBlocks = Array.isArray(params?.prompt) ? params.prompt : [];
    const promptText = promptBlocks
      .filter((b) => b && b.type === "text" && typeof b.text === "string")
      .map((b) => b.text)
      .join("\n");

    if (gatedSetup && promptText === "Abandoned during setup") {
      writeFileSync(path.join(process.cwd(), "abandoned-prompt"), "");
    }

    const waitsAfterPartial = promptText.endsWith("Fail after partial output");
    if (mode === "error" || (reportsSession &&
        (waitsAfterPartial || promptText.endsWith("Fail this turn") ||
          promptText.endsWith("Fail without output")))) {
      if (reportsSession && !promptText.endsWith("Fail without output")) {
        sendPromptChunk(sessionId, "Partial answer.");
      }
      const fail = () => send({
        jsonrpc: "2.0",
        id,
        error: { code: -32000, message: "Simulated fake agent error" }
      });
      if (waitsAfterPartial) afterRelease("release-failure", fail);
      else fail();
      return;
    }

    send({
      jsonrpc: "2.0",
      method: "session/update",
      params: {
        sessionId,
        update: {
          sessionUpdate: "agent_thought_chunk",
          content: { type: "text", text: mode === "hold-turn" ? `Considering prompt. PID ${process.pid}` : "Considering prompt." }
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
    if (mode === "gated-echo" && promptText === "Signal queue barrier") {
      writeFileSync(path.join(process.cwd(), "queue-barrier"), "");
    }

    if (reportsSession && promptText === "Invalidate native session") invalidSessionId = sessionId;

    const answer = reportsSession
      ? JSON.stringify({
        sessionId, prompt: promptText, model: sessionModels.get(sessionId),
        nativeSystemPrompt: sessionPrompts.get(sessionId),
        hasControlToken: Boolean(process.env.ACPR_BRIDGE_TOKEN)
      })
      : `Echo: ${promptText}`;
    if (mode === "gated-echo" && promptText === "First") {
      afterRelease("release-turn", () => finishPrompt(id, sessionId, answer));
    } else if (reportsSession && promptText.endsWith("Hold original async")) {
      writeFileSync(path.join(process.cwd(), "async-turn-held"), "");
      afterRelease("release-turn", () => finishPrompt(id, sessionId, answer));
    } else {
      finishPrompt(id, sessionId, answer);
    }
    if (reportsSession && promptText === "Disconnect after this turn") {
      process.stdout.write("", () => {
        const unpublished = `${failNextLoad}.${process.pid}`;
        writeFileSync(unpublished, String(process.pid));
        renameSync(unpublished, failNextLoad);
        process.exit(0);
      });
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
