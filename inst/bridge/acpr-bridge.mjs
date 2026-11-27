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
  conversationsById.delete(conv.id);
  conversationsByToken.delete(conv.token);
  if (conv.session) await closeSession(conv, conv.session, "conversation-closed");
  if (conv.runtime && typeof conv.runtime.shutdown === "function") {
    try {
      await conv.runtime.shutdown();
    } catch {
      // best effort cleanup
    }
  }
  if (conv.cwdIsTemp && conv.cwd && fs.existsSync(conv.cwd)) {
    try {
      fs.rmSync(conv.cwd, { recursive: true, force: true });
    } catch {
      // best effort cleanup
    }
  }
}

async function closeSession(conv, session, reason) {
  try {
    await conv.runtime.close({ handle: session.handle, reason, discardPersistentState: true });
  } catch {
    // best effort cleanup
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
    cwdIsTemp: Boolean(body.cwdIsTemp),
    permissions: body.permissions || "deny-all",
    fs: Boolean(body.fs),
    terminal: Boolean(body.terminal),
    systemPrompt: body.systemPrompt || null,
    model: body.model || null,
    reasoningEffort: body.reasoningEffort || null,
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
    session: null,
    sessionCounter: 0
  };

  if (cfg.reasoningEffort) {
    try {
      conv.session = await startConversationSession(conv, cfg.systemPrompt || "", cfg.model);
    } catch (err) {
      await closeConversation(conv);
      sendConversationError(res, err);
      return;
    }
  }

  conversationsById.set(id, conv);
  conversationsByToken.set(token, conv);
  sendJson(res, 200, { id, token });
}

function sendConversationError(res, err) {
  const unsupported = err.code === "ACP_BACKEND_UNSUPPORTED_CONTROL";
  sendJson(res, unsupported ? 400 : 500, {
    error: {
      message: err.message || String(err),
      type: unsupported ? "acpr_error_unsupported" : "acpr_error_agent"
    }
  });
}

async function selectConversationModel(conv, session, model) {
  if (!model || model === session.model) return;
  if (!conv.runtime.setModel) {
    throw Object.assign(new Error("This ACP runtime does not support model selection."), {
      code: "ACP_BACKEND_UNSUPPORTED_CONTROL"
    });
  }
  await conv.runtime.setModel({ handle: session.handle, model });
  session.model = model;
}

async function startConversationSession(conv, systemPrompt, model) {
  conv.sessionCounter += 1;
  const ensureInput = {
    sessionKey: `acpr-${conv.id}-${conv.sessionCounter}`,
    agent: conv.agentName,
    mode: "persistent",
    cwd: conv.cfg.cwd
  };
  if (conv.sessionCounter === 1 && conv.cfg.resumeSessionId) {
    ensureInput.resumeSessionId = conv.cfg.resumeSessionId;
  }
  if (conv.agentName === "claude" && systemPrompt) {
    ensureInput.sessionOptions = {
      systemPrompt: { mode: "replace", text: systemPrompt }
    };
  }

  const handle = await conv.runtime.ensureSession(ensureInput);
  const session = { handle, model: null, turnHashes: null, systemPrompt };
  try {
    await selectConversationModel(conv, session, model);
    if (conv.cfg.reasoningEffort) {
      const key = "reasoning_effort";
      const capabilities = await conv.runtime.getCapabilities?.({ handle });
      if (!conv.runtime.setConfigOption || !capabilities?.configOptionKeys?.includes(key)) {
        throw Object.assign(new Error("This ACP session does not advertise the reasoning_effort configuration option."), {
          code: "ACP_BACKEND_UNSUPPORTED_CONTROL"
        });
      }
      await conv.runtime.setConfigOption({ handle, key, value: conv.cfg.reasoningEffort });
    }
  } catch (err) {
    await closeSession(conv, session, "session-configuration-failed");
    throw err;
  }
  return session;
}

async function handleChatCompletions(req, res, conv) {
  const body = await readJsonBody(req);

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
  if (rawMessages.some((message) => {
    const content = message?.content;
    if (content == null || typeof content === "string") return false;
    return !Array.isArray(content) || content.some((part) =>
      typeof part !== "string" && (part?.type !== "text" || typeof part.text !== "string"));
  })) {
    sendJson(res, 400, {
      error: {
        message: "ACP chats cannot forward images, PDFs, or other documents. Supply text instead.",
        type: "acpr_error_unsupported",
        code: "acpr_unsupported_content"
      }
    });
    return;
  }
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
  const systemPrompt = systemParts.length > 0
    ? systemParts.join("\n\n")
    : (conv.cfg.systemPrompt || "");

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
  const priorHashes = priorMessages.map((m) => hashMessage(m.role, m.text));

  let session = conv.session;
  conv.session = null;
  const isPrefixMatch =
    session?.turnHashes != null &&
    session.systemPrompt === systemPrompt &&
    priorHashes.length === session.turnHashes.length &&
    priorHashes.every((h, idx) => h === session.turnHashes[idx]);

  const requestedModel = body.model && body.model !== conv.cfg.agent ? body.model : conv.cfg.model;
  let promptText = latestUser.text;

  try {
    if (!isPrefixMatch) {
      if (session && (session.turnHashes !== null || session.systemPrompt !== systemPrompt)) {
        await closeSession(conv, session, "history-diverged");
        session = null;
      }
      promptText = buildTranscriptPrompt(
        conv.agentName === "claude" ? "" : systemPrompt,
        priorMessages,
        latestUser.text
      );
    }
    if (session) {
      await selectConversationModel(conv, session, requestedModel);
    } else {
      session = await startConversationSession(conv, systemPrompt, requestedModel);
    }
  } catch (err) {
    if (session) await closeSession(conv, session, "session-configuration-failed");
    sendConversationError(res, err);
    return;
  }

  const stream = Boolean(body.stream);
  const completionId = `chatcmpl-${crypto.randomUUID()}`;
  const created = Math.floor(Date.now() / 1000);
  const modelName = session.model || conv.cfg.agent;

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

  try {
    const events = conv.runtime.runTurn({
      handle: session.handle,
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

    session.turnHashes = [
      ...priorHashes,
      hashMessage("user", latestUser.text),
      hashMessage("assistant", assistantText)
    ];
    if (!conv.session && conversationsById.has(conv.id)) {
      conv.session = session;
    } else {
      await closeSession(conv, session, "session-not-retained");
    }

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
    if (conv.session === session) conv.session = null;
    await closeSession(conv, session, "turn-failed");
    if (stream) {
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

async function handleModels(res, url) {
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
    const command = agentCommand ? JSON.parse(agentCommand) : createAgentRegistry().resolve(agent);
    const inspectOpts = {
      agentCommand: command,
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
        conversations: conversationsById.size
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
      if (conv) {
        await closeConversation(conv);
      }
      sendJson(res, 200, { deleted: Boolean(conv), id });
      return;
    }

    if (req.method === "GET" && url.pathname === "/v1/models") {
      if (!safeEqual(bearer, CONTROL_TOKEN)) {
        sendJson(res, 401, { error: { message: "Unauthorized" } });
        return;
      }
      await handleModels(res, url);
      return;
    }

    if (req.method === "POST" && url.pathname === "/v1/chat/completions") {
      const conv = conversationsByToken.get(bearer);
      if (!conv) {
        sendJson(res, 401, { error: { message: "Unknown conversation token" } });
        return;
      }
      await handleChatCompletions(req, res, conv);
      return;
    }

    sendJson(res, 404, { error: { message: `Not found: ${req.method} ${url.pathname}` } });
  } catch (err) {
    sendJson(res, 500, { error: { message: err.message || String(err) } });
  }
});

async function shutdown() {
  for (const conv of Array.from(conversationsById.values())) {
    await closeConversation(conv);
  }
  server.close(() => process.exit(0));
  setTimeout(() => process.exit(0), 2000).unref();
}

process.on("SIGTERM", shutdown);
process.on("SIGINT", shutdown);

server.listen(PORT, HOST, () => {
  const addr = server.address();
  process.stdout.write(JSON.stringify({ port: addr.port, pid: process.pid }) + "\n");
});
