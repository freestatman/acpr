#!/usr/bin/env node
import http from "node:http";
import crypto from "node:crypto";
import path from "node:path";
import fs from "node:fs";
import { pathToFileURL } from "node:url";

const ACPX_RUNTIME_PATH = process.env.ACPR_ACPX_RUNTIME;
const CONTROL_TOKEN = process.env.ACPR_BRIDGE_TOKEN || crypto.randomBytes(24).toString("hex");
const HOST = "127.0.0.1";
const PORT = Number(process.env.ACPR_BRIDGE_PORT || 0);

if (!ACPX_RUNTIME_PATH || !fs.existsSync(ACPX_RUNTIME_PATH)) {
  process.stderr.write(`ACPR_ACPX_RUNTIME not found: ${ACPX_RUNTIME_PATH || "(unset)"}\n`);
  process.exit(2);
}

const runtimeMod = await import(pathToFileURL(ACPX_RUNTIME_PATH).href);
const { createAcpRuntime, createAgentRegistry, inspectAgentModels } = runtimeMod;

class MemorySessionStore {
  constructor() {
    this.map = new Map();
  }
  async load(sessionId) {
    return this.map.get(sessionId);
  }
  async save(record) {
    this.map.set(record.acpxRecordId, structuredClone(record));
  }
}

function hashMessage(role, text) {
  return crypto
    .createHash("sha256")
    .update(`${role}\0${text}`)
    .digest("hex");
}

function normalizeMessageContent(content) {
  if (typeof content === "string") return content;
  if (Array.isArray(content)) {
    return content
      .map((part) => {
        if (typeof part === "string") return part;
        if (part && part.type === "text" && typeof part.text === "string") return part.text;
        return "";
      })
      .filter(Boolean)
      .join("\n");
  }
  return "";
}

function buildTranscriptPrompt(systemPrompt, priorMessages, latestUserText) {
  const parts = [];
  if (systemPrompt && systemPrompt.trim()) {
    parts.push(`System instructions:\n${systemPrompt.trim()}`);
  }
  if (priorMessages.length > 0) {
    const lines = priorMessages.map((m) => {
      const label = m.role === "assistant" ? "Assistant" : "User";
      return `${label}: ${m.text}`;
    });
    parts.push(`Previous conversation:\n${lines.join("\n\n")}`);
  }
  parts.push(latestUserText);
  return parts.join("\n\n");
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    req.on("data", (c) => chunks.push(c));
    req.on("end", () => {
      const raw = Buffer.concat(chunks).toString("utf8");
      if (!raw.trim()) {
        resolve({});
        return;
      }
      try {
        resolve(JSON.parse(raw));
      } catch (err) {
        reject(new Error(`Invalid JSON body: ${err.message}`));
      }
    });
    req.on("error", reject);
  });
}

function sendJson(res, status, obj) {
  const payload = JSON.stringify(obj);
  res.writeHead(status, {
    "Content-Type": "application/json",
    "Content-Length": Buffer.byteLength(payload)
  });
  res.end(payload);
}

function extractBearer(req) {
  const auth = req.headers.authorization || "";
  if (auth.startsWith("Bearer ")) {
    return auth.slice(7).trim();
  }
  return "";
}

function safeEqual(a, b) {
  if (!a || !b) return false;
  const ab = Buffer.from(a);
  const bb = Buffer.from(b);
  if (ab.length !== bb.length) return false;
  return crypto.timingSafeEqual(ab, bb);
}

/** @type {Map<string, any>} */
const conversationsById = new Map();
/** @type {Map<string, any>} */
const conversationsByToken = new Map();

function createConversationRuntime(cfg) {
  const overrides = {};
  let agentName = cfg.agent;
  if (cfg.agentCommand) {
    agentName = cfg.agent ? `acpr-${cfg.agent}` : "acpr-custom";
    overrides[agentName] = cfg.agentCommand;
  }
  const agentRegistry = createAgentRegistry({ overrides });
  const sessionStore = new MemorySessionStore();

  const runtimeOpts = {
    cwd: cfg.cwd,
    sessionStore,
    agentRegistry,
    permissionMode: cfg.permissions || "deny-all",
    nonInteractivePermissions: "deny",
    fs: cfg.fs === true,
    terminal: cfg.terminal === true,
    timeoutMs: cfg.timeoutMs || undefined
  };

  if (cfg.agentEnv && typeof cfg.agentEnv === "object" && Object.keys(cfg.agentEnv).length > 0) {
    runtimeOpts.agentProcessEnv = cfg.agentEnv;
  }

  const runtime = createAcpRuntime(runtimeOpts);

  return { runtime, agentName };
}

async function closeConversation(conv) {
  conversationsByToken.delete(conv.token);
  await conv.pending;
  if (conv.handle && conv.runtime) {
    try {
      await conv.runtime.close({
        handle: conv.handle,
        reason: "conversation-closed",
        discardPersistentState: true
      });
    } catch {
      // best effort cleanup
    }
  }
  if (conv.runtime && typeof conv.runtime.shutdown === "function") {
    try {
      await conv.runtime.shutdown();
    } catch {
      // best effort cleanup
    }
  }
  removeConversationDirectory(conv);
  conversationsById.delete(conv.id);
}

function removeConversationDirectory(conv) {
  if (conv.cfg.cwdIsTemp) {
    try {
      fs.rmSync(conv.cfg.cwd, { recursive: true, force: true });
    } catch {
      // best effort cleanup
    }
  }
}

async function handleCreateConversation(req, res) {
  const body = await readJsonBody(req);
  const id = crypto.randomUUID();
  const token = crypto.randomBytes(24).toString("hex");

  const cfg = {
    agent: body.agent || "claude",
    agentCommand: body.agentCommand || null,
    agentEnv: body.agentEnv && typeof body.agentEnv === "object" ? body.agentEnv : null,
    cwd: body.cwd || process.cwd(),
    cwdIsTemp: body.cwdIsTemp === true && typeof body.cwd === "string" && path.isAbsolute(body.cwd),
    permissions: body.permissions || "deny-all",
    fs: Boolean(body.fs),
    terminal: Boolean(body.terminal),
    model: body.model || null,
    resumeSessionId: body.resumeSessionId || null,
    showActivity: Boolean(body.showActivity),
    timeoutMs: body.timeoutMs ? Number(body.timeoutMs) : null
  };

  const { runtime, agentName } = createConversationRuntime(cfg);

  const conv = {
    id,
    token,
    cfg,
    agentName,
    runtime,
    handle: null,
    sessionCounter: 0,
    turnHashes: [],
    needsSeed: true,
    currentModel: null,
    pending: Promise.resolve()
  };

  conversationsById.set(id, conv);
  conversationsByToken.set(token, conv);

  sendJson(res, 200, { id, token });
}

async function handleChatCompletions(body, res, conv) {
  if (Array.isArray(body.tools) && body.tools.length > 0) {
    sendJson(res, 400, {
      error: {
        message: "Tool calling (register_tool()) is not yet supported by acpr.",
        type: "acpr_error_unsupported",
        code: "acpr_unsupported_tools"
      }
    });
    return;
  }

  if (body.response_format && body.response_format.type && body.response_format.type !== "text") {
    sendJson(res, 400, {
      error: {
        message: "Structured output (chat_structured()) is not yet supported by acpr.",
        type: "acpr_error_unsupported",
        code: "acpr_unsupported_structured"
      }
    });
    return;
  }

  const rawMessages = Array.isArray(body.messages) ? body.messages : [];
  const systemParts = [];
  const nonSystem = [];

  for (const m of rawMessages) {
    const role = m?.role || "";
    const text = normalizeMessageContent(m?.content);
    if (role === "system" || role === "developer") {
      if (text) systemParts.push(text);
    } else if (role === "user" || role === "assistant") {
      nonSystem.push({ role, text });
    }
  }
  const systemPrompt = systemParts.join("\n\n");

  if (nonSystem.length === 0 || nonSystem[nonSystem.length - 1].role !== "user") {
    sendJson(res, 400, {
      error: {
        message: "Last message must be a user message.",
        type: "invalid_request_error",
        code: "invalid_messages"
      }
    });
    return;
  }

  const priorMessages = nonSystem.slice(0, -1);
  const latestUser = nonSystem[nonSystem.length - 1];
  const priorHashes = [
    hashMessage("system", systemPrompt),
    ...priorMessages.map((m) => hashMessage(m.role, m.text))
  ];

  const isPrefixMatch =
    conv.handle !== null &&
    priorHashes.length === conv.turnHashes.length &&
    priorHashes.every((h, idx) => h === conv.turnHashes[idx]);

  if (!isPrefixMatch) {
    conv.turnHashes = [];
    if (conv.handle) {
      try {
        await conv.runtime.close({
          handle: conv.handle,
          reason: "history-diverged",
          discardPersistentState: true
        });
      } catch {
        // ignore close failure on fork
      }
      conv.handle = null;
    }

    conv.sessionCounter += 1;
    const sessionKey = `acpr-${conv.id}-${conv.sessionCounter}`;
    const isClaude = conv.agentName === "claude";
    const ensureInput = {
      sessionKey,
      agent: conv.agentName,
      mode: "persistent",
      cwd: conv.cfg.cwd
    };

    if (conv.cfg.resumeSessionId) {
      ensureInput.resumeSessionId = conv.cfg.resumeSessionId;
    }

    if (isClaude && systemPrompt) {
      ensureInput.sessionOptions = {
        systemPrompt: { mode: "replace", text: systemPrompt }
      };
    }

    conv.handle = await conv.runtime.ensureSession(ensureInput);
    conv.currentModel = null;
    conv.turnHashes = priorHashes;
    conv.needsSeed = true;
  }

  try {
    const requestedModel = body.model && body.model !== conv.cfg.agent ? body.model : conv.cfg.model;
    if (requestedModel && requestedModel !== conv.currentModel) {
      await conv.runtime.setModel({
        handle: conv.handle,
        model: requestedModel
      });
      conv.currentModel = requestedModel;
    }

    const stream = Boolean(body.stream);
    const completionId = `chatcmpl-${crypto.randomUUID()}`;
    const created = Math.floor(Date.now() / 1000);
    const modelName = conv.currentModel || conv.cfg.agent;

    let assistantText = "";
    let thinkingText = "";
    let firstChunk = true;

    if (stream) {
      res.writeHead(200, {
        "Content-Type": "text/event-stream",
        "Cache-Control": "no-cache",
        Connection: "keep-alive"
      });
    }

    const writeSseDelta = (delta, finishReason = null) => {
      const chunk = {
        id: completionId,
        object: "chat.completion.chunk",
        created,
        model: modelName,
        choices: [
          {
            index: 0,
            delta,
            finish_reason: finishReason
          }
        ]
      };
      res.write(`data: ${JSON.stringify(chunk)}\n\n`);
    };

    const promptText = conv.needsSeed
      ? buildTranscriptPrompt(conv.agentName === "claude" ? "" : systemPrompt, priorMessages, latestUser.text)
      : latestUser.text;
    conv.needsSeed = false;
    conv.cfg.resumeSessionId = null;
    conv.turnHashes = [];
    const events = conv.runtime.runTurn({
      handle: conv.handle,
      text: promptText,
      mode: "prompt",
      requestId: crypto.randomUUID(),
      timeoutMs: conv.cfg.timeoutMs || undefined
    });

    for await (const ev of events) {
      if (ev.type === "text_delta" && typeof ev.text === "string" && ev.text.length > 0) {
        if (ev.stream === "thought") {
          thinkingText += ev.text;
          if (stream) {
            const delta = firstChunk
              ? { role: "assistant", reasoning_content: ev.text }
              : { reasoning_content: ev.text };
            firstChunk = false;
            writeSseDelta(delta);
          }
        } else {
          assistantText += ev.text;
          if (stream) {
            const delta = firstChunk
              ? { role: "assistant", content: ev.text }
              : { content: ev.text };
            firstChunk = false;
            writeSseDelta(delta);
          }
        }
      } else if (ev.type === "tool_call" && conv.cfg.showActivity && ev.title) {
        const note = `\n[${ev.title}${ev.status ? ` (${ev.status})` : ""}]\n`;
        assistantText += note;
        if (stream) {
          const delta = firstChunk
            ? { role: "assistant", content: note }
            : { content: note };
          firstChunk = false;
          writeSseDelta(delta);
        }
      } else if (ev.type === "error") {
        throw new Error(ev.message || "ACP turn failed");
      }
    }

    conv.turnHashes = [
      ...priorHashes,
      hashMessage("user", latestUser.text),
      hashMessage("assistant", assistantText)
    ];

    if (stream) {
      if (firstChunk) {
        writeSseDelta({ role: "assistant", content: "" });
      }
      writeSseDelta({}, "stop");
      res.write("data: [DONE]\n\n");
      res.end();
    } else {
      const message = {
        role: "assistant",
        content: assistantText
      };
      if (thinkingText) {
        message.reasoning_content = thinkingText;
      }
      sendJson(res, 200, {
        id: completionId,
        object: "chat.completion",
        created,
        model: modelName,
        choices: [
          {
            index: 0,
            message,
            finish_reason: "stop"
          }
        ]
      });
    }
  } catch (err) {
    if (res.headersSent) {
      res.write(
        `data: ${JSON.stringify({
          error: { message: err.message || String(err), type: "acpr_error_agent" }
        })}\n\n`
      );
      res.write("data: [DONE]\n\n");
      res.end();
    } else {
      sendJson(res, 500, {
        error: { message: err.message || String(err), type: "acpr_error_agent" }
      });
    }
  }
}

async function handleModels(req, res, url) {
  const agent = url.searchParams.get("agent") || "claude";
  const cwd = url.searchParams.get("cwd") || process.cwd();
  const agentCommand = url.searchParams.get("agentCommand") || null;
  const agentEnvRaw = url.searchParams.get("agentEnv") || null;
  let agentEnv = null;
  if (agentEnvRaw) {
    try {
      const parsedEnv = JSON.parse(agentEnvRaw);
      if (parsedEnv && typeof parsedEnv === "object") {
        agentEnv = parsedEnv;
      }
    } catch {
      // ignore invalid agentEnv query param
    }
  }

  try {
    const registry = createAgentRegistry();
    let cmdArgv;
    if (agentCommand) {
      cmdArgv = agentCommand.split(/\s+/).filter(Boolean);
    } else {
      const resolved = registry.resolve(agent);
      cmdArgv = Array.isArray(resolved) ? resolved : resolved.split(/\s+/).filter(Boolean);
    }

    const inspectOpts = {
      agentCommand: cmdArgv,
      cwd,
      timeoutMs: 30000
    };
    if (agentEnv && Object.keys(agentEnv).length > 0) {
      inspectOpts.agentProcessEnv = agentEnv;
    }

    const models = await inspectAgentModels(inspectOpts);

    const data = [];
    if (models && Array.isArray(models.availableModels) && models.availableModels.length > 0) {
      for (const m of models.availableModels) {
        data.push({ id: m.modelId, object: "model", name: m.name || m.modelId });
      }
    } else if (models && Array.isArray(models.availableModelIds)) {
      for (const id of models.availableModelIds) {
        data.push({ id, object: "model", name: id });
      }
    }

    sendJson(res, 200, { object: "list", data });
  } catch (err) {
    sendJson(res, 500, {
      error: { message: err.message || String(err), type: "acpr_error_agent" }
    });
  }
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url || "/", `http://${HOST}`);
    const bearer = extractBearer(req);

    if (req.method === "GET" && url.pathname === "/health") {
      if (!safeEqual(bearer, CONTROL_TOKEN)) {
        sendJson(res, 401, { error: { message: "Unauthorized" } });
        return;
      }
      sendJson(res, 200, {
        ok: true,
        pid: process.pid,
        conversations: conversationsByToken.size
      });
      return;
    }

    if (req.method === "POST" && url.pathname === "/v1/conversations") {
      if (!safeEqual(bearer, CONTROL_TOKEN)) {
        sendJson(res, 401, { error: { message: "Unauthorized" } });
        return;
      }
      await handleCreateConversation(req, res);
      return;
    }

    if (req.method === "DELETE" && url.pathname.startsWith("/v1/conversations/")) {
      if (!safeEqual(bearer, CONTROL_TOKEN)) {
        sendJson(res, 401, { error: { message: "Unauthorized" } });
        return;
      }
      const id = decodeURIComponent(url.pathname.slice("/v1/conversations/".length));
      const conv = conversationsById.get(id);
      const deleted = Boolean(conv && conversationsByToken.has(conv.token));
      if (deleted) await closeConversation(conv);
      sendJson(res, 200, { deleted, id });
      return;
    }

    if (req.method === "GET" && url.pathname === "/v1/models") {
      if (!safeEqual(bearer, CONTROL_TOKEN) && !conversationsByToken.has(bearer)) {
        sendJson(res, 401, { error: { message: "Unauthorized" } });
        return;
      }
      await handleModels(req, res, url);
      return;
    }

    if (req.method === "POST" && url.pathname === "/v1/chat/completions") {
      const conv = conversationsByToken.get(bearer);
      if (!conv) {
        sendJson(res, 401, { error: { message: "Unknown conversation token" } });
        return;
      }
      const body = await readJsonBody(req);
      if (!conversationsByToken.has(bearer)) {
        sendJson(res, 401, { error: { message: "Unknown conversation token" } });
        return;
      }
      const turn = conv.pending.then(() => handleChatCompletions(body, res, conv));
      conv.pending = turn.catch(() => {});
      await turn;
      return;
    }

    sendJson(res, 404, { error: { message: `Not found: ${req.method} ${url.pathname}` } });
  } catch (err) {
    sendJson(res, 500, { error: { message: err.message || String(err) } });
  }
});

async function shutdown() {
  if (!server.listening) return;
  server.close();
  server.closeAllConnections();
  conversationsByToken.clear();
  process.once("exit", () => {
    for (const conv of conversationsById.values()) removeConversationDirectory(conv);
  });
  setTimeout(() => process.exit(0), 750).unref();
  await Promise.allSettled(Array.from(conversationsById.values(), conv => conv.runtime.shutdown()));
  process.exit(0);
}

process.on("SIGTERM", shutdown);
process.on("SIGINT", shutdown);

server.listen(PORT, HOST, () => {
  const addr = server.address();
  process.stdout.write(JSON.stringify({ port: addr.port, pid: process.pid }) + "\n");
});
