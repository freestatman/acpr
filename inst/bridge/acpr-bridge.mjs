#!/usr/bin/env node
import http from "node:http";
import crypto from "node:crypto";
import path from "node:path";
import fs from "node:fs";
import { fileURLToPath, pathToFileURL } from "node:url";

const ACPX_RUNTIME_PATH = process.env.ACPR_ACPX_RUNTIME;
const CONTROL_TOKEN = process.env.ACPR_BRIDGE_TOKEN || crypto.randomBytes(24).toString("hex");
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
    mcpServers: () => cfg.mcpServers,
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
  conv.pending?.cancel();
  conversationsById.delete(conv.id);
  conversationsByToken.delete(conv.token);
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
  if (conv.cwdIsTemp && conv.cwd && fs.existsSync(conv.cwd)) {
    try {
      fs.rmSync(conv.cwd, { recursive: true, force: true });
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
    mcpServers: [],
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
    currentModel: null
  };

  conversationsById.set(id, conv);
  conversationsByToken.set(token, conv);

  sendJson(res, 200, { id, token });
}

async function handleChatCompletions(req, res, conv) {
  const body = await readJsonBody(req);

  const messages = body.messages || [];
  const last = messages.at(-1);
  if (last?.role === "tool") {
    if (!conv.pending || last.tool_call_id !== conv.pending.id) {
      return sendJson(res, 400, { error: { message: "Unexpected tool result" } });
    }
    conv.pending.resume(res, body);
    return;
  }
  if (conv.busy) {
    return sendJson(res, 409, { error: { message: "A turn is already in progress" } });
  }
  conv.busy = true;
  try {
    await runChatTurn(conv, body, res);
  } finally {
    conv.pending?.cancel();
    conv.callTool = null;
    conv.busy = false;
  }
}

function historyMessages(messages) {
  return messages.flatMap(m => {
    const text = normalizeMessageContent(m.content);
    if (m.role === "tool") return [{ role: "user", text: "Tool result: " + text }];
    if (m.role === "assistant" && m.tool_calls?.length) {
      return [{ role: "assistant", text: text + JSON.stringify(m.tool_calls) }];
    }
    return ["user", "assistant"].includes(m.role) ? [{ role: m.role, text }] : [];
  });
}

async function runChatTurn(conv, body, res) {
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
  const nonSystem = historyMessages(rawMessages);

  for (const m of rawMessages) {
    const role = m?.role || "";
    const text = normalizeMessageContent(m?.content);
    if (role === "system" || role === "developer") {
      if (text) systemParts.push(text);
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

  const tools = (body.tools || []).map(({ function: fn }) => ({
    name: fn.name, description: fn.description,
    inputSchema: fn.parameters || { type: "object", properties: {} }
  }));
  const toolKey = JSON.stringify(tools);
  const isPrefixMatch =
    conv.systemPrompt === systemPrompt &&
    conv.toolKey === toolKey &&
    conv.handle !== null &&
    priorHashes.length === conv.turnHashes.length &&
    priorHashes.every((h, idx) => h === conv.turnHashes[idx]);

  let promptText = latestUser.text;

  if (!isPrefixMatch) {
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
      conv.currentModel = null;
    }

    conv.systemPrompt = systemPrompt;
    conv.toolKey = toolKey;
    conv.tools = tools;
    conv.mcpToken = crypto.randomBytes(24).toString("hex");
    conv.cfg.mcpServers = tools.length ? [{
      name: "ellmer", command: process.execPath,
      args: [fileURLToPath(new URL("./ellmer-mcp.mjs", import.meta.url)),
        `http://${HOST}:${server.address().port}/mcp/${conv.id}`],
      env: [{ name: "ACPR_MCP_TOKEN", value: conv.mcpToken }]
    }] : [];
    conv.sessionCounter += 1;
    const sessionKey = `acpr-${conv.id}-${conv.sessionCounter}`;
    const isClaude = conv.agentName === "claude";
    const ensureInput = {
      sessionKey,
      agent: conv.agentName,
      mode: "persistent",
      cwd: conv.cfg.cwd
    };

    if (conv.sessionCounter === 1 && conv.cfg.resumeSessionId) {
      ensureInput.resumeSessionId = conv.cfg.resumeSessionId;
    }

    if (isClaude && systemPrompt) {
      ensureInput.sessionOptions = {
        systemPrompt: { mode: "replace", text: systemPrompt }
      };
    }

    conv.handle = await conv.runtime.ensureSession(ensureInput);
    promptText = buildTranscriptPrompt(
      isClaude ? "" : systemPrompt,
      priorMessages,
      latestUser.text
    );
  }

  const requestedModel = body.model && body.model !== conv.cfg.agent ? body.model : conv.cfg.model;
  if (requestedModel && requestedModel !== conv.currentModel && typeof conv.runtime.setModel === "function") {
    await conv.runtime.setModel({
      handle: conv.handle,
      model: requestedModel
    });
    conv.currentModel = requestedModel;
  }

  let stream = Boolean(body.stream);
  let completionId = `chatcmpl-${crypto.randomUUID()}`;
  const created = Math.floor(Date.now() / 1000);
  const modelName = requestedModel || conv.cfg.agent;

  let assistantText = "";
  let thinkingText = "";
  let firstChunk = true;

  const startResponse = () => {
    if (!stream) return;
    res.writeHead(200, {
      "Content-Type": "text/event-stream",
      "Cache-Control": "no-cache",
      Connection: "keep-alive"
    });
  };
  startResponse();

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

  // A single ACP turn can span multiple ellmer HTTP requests. Pause the
  // MCP reply while ellmer evaluates the registered function in R.
  let history = [...priorHashes, hashMessage("user", latestUser.text)];
  conv.callTool = (params, reply) => {
    if (!conversationsById.has(conv.id) || conv.pending || res.destroyed || res.writableEnded ||
        !tools.some(tool => tool.name === params?.name)) {
      return reply({ error: { code: -32602, message: "Unknown tool or busy turn" } });
    }
    const id = "call_" + crypto.randomUUID();
    const call = { id, type: "function", function: {
      name: params.name, arguments: JSON.stringify(params.arguments ?? {})
    } };
    const timer = setTimeout(() => conv.pending?.cancel(), Math.min(conv.cfg.timeoutMs || 120000, 2147483647));
    conv.pending = {
      id,
      cancel() {
        clearTimeout(timer);
        conv.pending = null;
        reply({ error: { code: -32603, message: "Tool call cancelled" } });
      },
      resume(next, request) {
        clearTimeout(timer);
        conv.pending = null;
        res = next;
        stream = Boolean(request.stream);
        completionId = "chatcmpl-" + crypto.randomUUID();
        assistantText = thinkingText = "";
        firstChunk = true;
        history = historyMessages(request.messages).map(m => hashMessage(m.role, m.text));
        startResponse();
        const text = normalizeMessageContent(request.messages.at(-1).content);
        reply({ result: { content: [{ type: "text", text }] } });
      }
    };
    if (stream) {
      writeSseDelta({ ...(firstChunk ? { role: "assistant" } : {}),
        tool_calls: [{ index: 0, ...call }] });
      writeSseDelta({}, "tool_calls");
      res.end("data: [DONE]\n\n");
    } else {
      sendJson(res, 200, {
        id: completionId, object: "chat.completion", created, model: modelName,
        choices: [{ index: 0, finish_reason: "tool_calls",
          message: { role: "assistant", content: assistantText || null, tool_calls: [call] } }]
      });
    }
  };

  try {
    const events = conv.runtime.runTurn({
      handle: conv.handle,
      text: promptText,
      mode: "prompt",
      requestId: crypto.randomUUID(),
      timeoutMs: conv.cfg.timeoutMs || undefined
    });

    for await (const ev of events) {
      if (res.writableEnded) continue;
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

    if (res.writableEnded) return;
    conv.turnHashes = [
      ...history,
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
    if (res.writableEnded) return;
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
      let parsedCmd = null;
      try {
        const maybe = JSON.parse(agentCommand);
        if (Array.isArray(maybe) && maybe.length > 0 && maybe.every((x) => typeof x === "string" && x.length > 0)) {
          parsedCmd = maybe;
        }
      } catch {
        // fall back to whitespace split for plain string commands
      }
      cmdArgv = parsedCmd || agentCommand.split(/\s+/).filter(Boolean);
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

    if (req.method === "POST" && url.pathname.startsWith("/mcp/")) {
      const conv = conversationsById.get(url.pathname.slice(5));
      if (!conv || !safeEqual(bearer, conv.mcpToken)) return sendJson(res, 401, {});
      const { method, params } = await readJsonBody(req);
      const reply = payload => sendJson(res, 200, payload);
      if (method === "tools/list") return reply({ result: { tools: conv.tools } });
      if (method === "tools/call" && conv.callTool) return conv.callTool(params, reply);
      return reply({ error: { code: -32601, message: "No active tool request" } });
    }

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
