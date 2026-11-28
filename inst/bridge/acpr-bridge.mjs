#!/usr/bin/env node
import http from "node:http";
import crypto from "node:crypto";
import path from "node:path";
import fs from "node:fs";
import { finished } from "node:stream/promises";
import { pathToFileURL } from "node:url";

const ACPX_RUNTIME_PATH = process.env.ACPR_ACPX_RUNTIME;
const CONTROL_TOKEN = process.env.ACPR_BRIDGE_TOKEN || crypto.randomBytes(24).toString("hex");
delete process.env.ACPR_BRIDGE_TOKEN;
const HOST = "127.0.0.1";
const PORT = Number(process.env.ACPR_BRIDGE_PORT || 0);

let runtimeMod;
try {
  runtimeMod = await import(pathToFileURL(ACPX_RUNTIME_PATH).href);
  const missing = ["createAcpRuntime", "createAgentRegistry", "inspectAgentModels"]
    .filter((name) => typeof runtimeMod[name] !== "function");
  if (missing.length > 0) {
    throw new TypeError(`Missing acpx runtime functions: ${missing.join(", ")}`);
  }
} catch (err) {
  fs.writeSync(1, JSON.stringify({ runtimeLoadError: String(err) }) + "\n");
  process.exit(2);
}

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
  delete(id) {
    this.map.delete(id);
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

function discoveryCommandForPlatform(command) {
  return process.platform === "win32" && typeof command === "string"
    ? command.trim().split(/\s+/u)
    : command;
}

function agentEnvironmentOptions(agent, agentEnv) {
  if (!agentEnv || Object.keys(agentEnv).length === 0) return {};

  if (agent === "claude" && agentEnv.CLAUDE_CONFIG_DIR) {
    throw Object.assign(
      new Error("The bridge cannot verify an isolated Claude profile before project and managed settings are applied."),
      { code: "ACP_BACKEND_UNSUPPORTED_CONTROL" }
    );
  }
  if (agent !== "codex" || !agentEnv.CODEX_HOME) return { agentProcessEnv: agentEnv };

  const blocked = [
    "CODEX_HOME",
    "CODEX_PATH",
    "CODEX_SQLITE_HOME",
    "CODEX_CONFIG",
    "DEFAULT_AUTH_REQUEST",
    "MODEL_PROVIDER",
    "CODEX_API_KEY",
    "CODEX_ACCESS_TOKEN",
    "CODEX_REFRESH_TOKEN_URL_OVERRIDE",
    "CODEX_REVOKE_TOKEN_URL_OVERRIDE",
    "CODEX_APP_SERVER_LOGIN_CLIENT_ID",
    "OPENAI_API_KEY",
    "OPENAI_BASE_URL"
  ];
  for (const name of Object.keys(process.env)) {
    const key = process.platform === "win32" ? name.toUpperCase() : name;
    if (!key.startsWith("ACPX_AUTH_") || !process.env[name]?.trim()) continue;
    const target = key.slice("ACPX_AUTH_".length).trim()
      .replace(/[^a-zA-Z0-9]+/g, "_").replace(/^_+|_+$/g, "").toUpperCase();
    if (blocked.includes(target)) {
      throw Object.assign(new Error(`An acpx authentication grant conflicts with the isolated ${agent} profile.`), {
        code: "ACP_BACKEND_UNSUPPORTED_CONTROL"
      });
    }
  }
  return { agentProcessEnv: agentEnv, agentProcessEnvBlock: blocked };
}

function createConversationRuntime(cfg) {
  const overrides = {};
  let agentName = cfg.agent;
  if (cfg.agentCommand) {
    agentName = cfg.agent ? `acpr-${cfg.agent}` : "acpr-custom";
    overrides[agentName] = cfg.agentCommand;
  }
  const agentRegistry = createAgentRegistry({ overrides });
  const adapterId = cfg.agentCommand ? undefined : agentRegistry.inspect(agentName)?.id;
  const sessionStore = new MemorySessionStore();

  const runtime = createAcpRuntime({
    cwd: cfg.cwd,
    sessionStore,
    agentRegistry,
    permissionMode: cfg.permissions || "deny-all",
    nonInteractivePermissions: "deny",
    fs: cfg.fs === true,
    terminal: cfg.terminal === true,
    timeoutMs: cfg.timeoutMs || undefined,
    ...agentEnvironmentOptions(cfg.agent, cfg.agentEnv)
  });

  return { runtime, agentName, adapterId, sessionStore };
}

async function closeConversation(conv) {
  conversationsById.delete(conv.id);
  conversationsByToken.delete(conv.token);
  conversationsByToken.delete(conv.detachedToken);
  if (conv.session) await closeSession(conv, conv.session, "conversation-closed");
  if (conv.runtime && typeof conv.runtime.shutdown === "function") {
    try {
      await conv.runtime.shutdown();
    } catch {
      // best effort cleanup
    }
  }
  if (conv.cfg.cwdIsTemp) {
    try {
      fs.rmSync(conv.cfg.cwd, { recursive: true, force: true });
    } catch {
      // best effort cleanup
    }
  }
}

async function closeSession(conv, session, reason) {
  try {
    await conv.runtime.close({
      handle: session.handle,
      reason,
      discardPersistentState: !session.borrowed
    });
  } catch {
    // best effort cleanup
  } finally {
    conv.sessionStore.delete(session.handle.acpxRecordId ?? session.handle.sessionKey);
  }
}

async function retainSession(conv, session, original, replaced = null) {
  const cached = conv.session;
  const canRetain = !cached || (!cached.borrowed && (session.borrowed || cached === replaced));
  if (original && conversationsById.has(conv.id) && canRetain) {
    conv.session = session;
    if (cached) await closeSession(conv, cached, "session-not-retained");
  } else {
    await closeSession(conv, session, "session-not-retained");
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
    reasoningEffort: body.reasoningEffort || null,
    resumeSessionId: body.resumeSessionId || null,
    showActivity: Boolean(body.showActivity),
    timeoutMs: body.timeoutMs ? Number(body.timeoutMs) : null
  };

  const conv = {
    id,
    token,
    detachedToken: crypto.randomBytes(24).toString("hex"),
    cfg,
    ...createConversationRuntime(cfg),
    session: null,
    sessionCounter: 0
  };

  conversationsById.set(id, conv);
  conversationsByToken.set(token, conv);
  conversationsByToken.set(conv.detachedToken, conv);
  sendJson(res, 200, { id, token, detachedToken: conv.detachedToken });
}

function conversationError(err) {
  const unsupported = err.code === "ACP_BACKEND_UNSUPPORTED_CONTROL" ||
    err.code === "ACP_MODEL_UNSUPPORTED" || err.acp?.code === -32601 || err.acp?.code === -32602;
  return {
    message: err.message || String(err),
    type: unsupported ? "acpr_error_unsupported" : "acpr_error_agent"
  };
}

function completionUsage(usage, agent) {
  if (!usage) return undefined;
  const { inputTokens, outputTokens, totalTokens, cachedReadTokens, cachedWriteTokens } = usage;
  const cached = (cachedReadTokens ?? 0) + (cachedWriteTokens ?? 0);
  const cacheExclusive = agent === "claude" || agent === "codex";
  return {
    prompt_tokens: cacheExclusive && inputTokens != null ? inputTokens + cached :
      cached === 0 ? inputTokens : undefined,
    completion_tokens: outputTokens,
    total_tokens: totalTokens,
    prompt_tokens_details: cacheExclusive && inputTokens != null && cachedReadTokens != null
      ? { cached_tokens: cachedReadTokens } : undefined
  };
}

async function configureSession(conv, session, model) {
  if (model === session.selection) return;
  session.selection = undefined;
  const { handle } = session;
  if (model || session.defaultModel !== undefined) {
    const defaultModel = session.defaultModel === undefined
      ? (await conv.runtime.getStatus({ handle })).models?.currentModelId ?? null
      : session.defaultModel;
    const target = model ?? defaultModel;
    if (!target) {
      throw Object.assign(new Error("This ACP session did not advertise a default model to restore."), {
        code: "ACP_BACKEND_UNSUPPORTED_CONTROL"
      });
    }
    await conv.runtime.setModel({ handle, model: target });
    session.defaultModel = defaultModel;
  }
  const value = conv.cfg.reasoningEffort;
  if (value) {
    const status = await conv.runtime.getStatus({ handle });
    const options = status.details?.configOptions ?? [];
    const effort = options.find((option) => option.category === "thought_level") ??
      options.find((option) => option.id === "reasoning_effort");
    if (effort?.type !== "select" ||
        !effort.options.flatMap((option) => option.options ?? [option]).some((option) => option.value === value)) {
      throw Object.assign(new Error(`This ACP session does not advertise reasoning_effort '${value}'.`), {
        code: "ACP_BACKEND_UNSUPPORTED_CONTROL"
      });
    }
    await conv.runtime.setConfigOption({ handle, key: effort.id, value });
  }
  session.selection = model;
}

async function startConversationSession(conv, systemPrompt, original) {
  conv.sessionCounter += 1;
  const resumeSessionId = original ? conv.cfg.resumeSessionId || undefined : undefined;
  if (resumeSessionId) conv.cfg.resumeSessionId = null;
  const ensureInput = {
    sessionKey: `acpr-${conv.id}-${conv.sessionCounter}`,
    agent: conv.agentName,
    mode: "persistent",
    cwd: conv.cfg.cwd,
    resumeSessionId
  };
  if (!resumeSessionId && conv.adapterId === "claude" && systemPrompt) {
    ensureInput.sessionOptions = { systemPrompt };
  }

  try {
    const handle = await conv.runtime.ensureSession(ensureInput);
    return { handle, borrowed: Boolean(resumeSessionId), turnHashes: null, systemPrompt };
  } catch (err) {
    if (resumeSessionId) conv.cfg.resumeSessionId = resumeSessionId;
    throw err;
  }
}

async function handleChatCompletions(req, res, conv, original) {
  const body = await readJsonBody(req);

  const rawMessages = Array.isArray(body.messages) ? body.messages : [];
  if ((Array.isArray(body.tools) && body.tools.length > 0) ||
      rawMessages.some((m) => m?.role === "tool" || m?.tool_calls?.length > 0)) {
    sendJson(res, 400, {
      error: {
        message: "ACP chats cannot forward R tool calls or results.",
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
  const priorHashes = priorMessages.map((m) => hashMessage(m.role, m.text));

  const cached = original ? conv.session : null;
  const isPrefixMatch =
    cached?.turnHashes != null &&
    cached.systemPrompt === systemPrompt &&
    priorHashes.length === cached.turnHashes.length &&
    priorHashes.every((h, idx) => h === cached.turnHashes[idx]);
  const isUnusedBorrowed = cached?.borrowed && cached.turnHashes === null;

  const requestedModel = body.model && body.model !== "acpr/default" ? body.model : null;
  let session;
  let statusBefore;

  try {
    if (isPrefixMatch || isUnusedBorrowed) {
      if (cached.failure) throw new Error(cached.failure);
      session = cached;
      conv.session = null;
    }
    session ??= await startConversationSession(conv, systemPrompt, original);
    await configureSession(conv, session, requestedModel);
    statusBefore = await conv.runtime.getStatus({ handle: session.handle });
  } catch (err) {
    if (session && (session.borrowed || isPrefixMatch)) {
      await retainSession(conv, session, original);
    } else if (session) {
      await closeSession(conv, session, "session-configuration-failed");
    }
    const error = conversationError(err);
    sendJson(res, error.type === "acpr_error_unsupported" ? 400 : 500, { error });
    return;
  }

  const stream = Boolean(body.stream);
  const promptText = isPrefixMatch ? latestUser.text : buildTranscriptPrompt(
    conv.adapterId === "claude" && !session.borrowed ? "" : systemPrompt,
    priorMessages,
    latestUser.text
  );
  const completionId = `chatcmpl-${crypto.randomUUID()}`;
  const created = Math.floor(Date.now() / 1000);
  const modelName = statusBefore.models?.currentModelId || requestedModel || conv.cfg.agent;

  let assistantText = "";
  let thinkingText = "";
  let firstChunk = true;

  const writeSseDelta = (delta, finishReason = null, usage) => {
    if (res.destroyed) return;
    if (!res.headersSent) {
      res.writeHead(200, {
        "Content-Type": "text/event-stream",
        "Cache-Control": "no-cache",
        Connection: "keep-alive"
      });
    }
    const chunk = {
      id: completionId,
      object: "chat.completion.chunk",
      created,
      model: modelName,
      usage,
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

  let submitted;
  try {
    const turn = conv.runtime.startTurn({
      handle: session.handle,
      text: promptText,
      mode: "prompt",
      requestId: crypto.randomUUID(),
      timeoutMs: conv.cfg.timeoutMs || undefined
    });
    submitted = turn.promptStarted.then(() => true, () => false);

    for await (const ev of turn.events) {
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
      }
    }

    const result = await turn.result;
    if (result.status === "failed") {
      throw Object.assign(new Error(result.error.message), { code: result.error.code });
    }
    if (result.status === "cancelled") throw new Error("ACP turn cancelled.");

    const statusAfter = await conv.runtime.getStatus({ handle: session.handle });
    if (res.destroyed) throw new Error("Completion client disconnected.");
    const before = statusBefore.usage?.perRequest ?? {};
    const after = statusAfter.usage?.perRequest ?? {};
    const usageKey = Object.keys(after).find((key) => !Object.hasOwn(before, key));
    const usage = completionUsage(usageKey === undefined ? undefined : after[usageKey], conv.adapterId);
    session.systemPrompt = systemPrompt;
    session.turnHashes = [
      ...priorHashes,
      hashMessage("user", latestUser.text),
      hashMessage("assistant", assistantText)
    ];
    if (stream) {
      if (firstChunk) {
        writeSseDelta({ role: "assistant", content: "" });
      }
      writeSseDelta({}, "stop", usage);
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
        usage,
        choices: [
          {
            index: 0,
            message,
            finish_reason: "stop"
          }
        ]
      });
    }
    await finished(res, { cleanup: true });
    await retainSession(conv, session, original, cached === session ? null : cached);
  } catch (err) {
    const error = conversationError(err);
    const promptSubmitted = await submitted;
    if (session.borrowed) {
      if (promptSubmitted) {
        session.failure = `Resumed ACP turn failed after submission: ${error.message} Reopen the native session to continue.`;
        error.message = session.failure;
      }
      await retainSession(conv, session, original);
    } else if (isPrefixMatch && !promptSubmitted) {
      await retainSession(conv, session, original);
    } else {
      await closeSession(conv, session, "turn-failed");
    }
    if (res.destroyed || res.writableEnded) return;
    if (res.headersSent) {
      res.write(`data: ${JSON.stringify({ error })}\n\n`);
      res.write("data: [DONE]\n\n");
      res.end();
    } else {
      sendJson(res, error.type === "acpr_error_unsupported" ? 400 : 500, { error });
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

  const environmentOptions = agentEnvironmentOptions(agent, agentEnv);
  try {
    const command = agentCommand ? JSON.parse(agentCommand) : createAgentRegistry().resolve(agent);
    const inspectOpts = {
      agentCommand: discoveryCommandForPlatform(command),
      cwd,
      timeoutMs: 30000,
      ...environmentOptions
    };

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
      await handleChatCompletions(req, res, conv, bearer === conv.token);
      return;
    }

    sendJson(res, 404, { error: { message: `Not found: ${req.method} ${url.pathname}` } });
  } catch (err) {
    if (err.code === "ACP_BACKEND_UNSUPPORTED_CONTROL") {
      sendJson(res, 400, { error: conversationError(err) });
      return;
    }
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
