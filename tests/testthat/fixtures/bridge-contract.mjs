import assert from "node:assert/strict";
import { once } from "node:events";
import { existsSync } from "node:fs";
import { mkdtemp, readFile, writeFile } from "node:fs/promises";
import { request as httpRequest } from "node:http";
import { createConnection } from "node:net";
import path from "node:path";
import { Readable } from "node:stream";
import test from "node:test";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { readFirstSseEvent } from "./sse-event.mjs";

const control = process.env.ACPR_TEST_TOKEN;
const agent = fileURLToPath(new URL("fake-agent.mjs", import.meta.url));

function request(method, endpoint, token, body) {
  return fetch(new URL(endpoint, process.env.ACPR_TEST_URL), {
    method,
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify(body)
  });
}

async function json(response) {
  const data = await response.json();
  assert.equal(response.status, 200, JSON.stringify(data));
  return data;
}

async function conversation(t, mode, config = {}) {
  const cwd = await mkdtemp(path.join(process.env.ACPR_TEST_DIR, "chat-"));
  const { id, token } = await json(await request("POST", "/v1/conversations", control, {
    agent: "fake",
    agentCommand: [process.execPath, agent],
    agentEnv: { FAKE_AGENT_MODE: mode },
    cwd,
    ...config
  }));
  const close = async () => json(await request("DELETE", `/v1/conversations/${id}`, control));
  const release = (name = "release-turn") => writeFile(path.join(cwd, name), "");
  t.after(async () => {
    if (mode === "gated-echo" && existsSync(cwd)) await release();
    await close();
  });
  const complete = (messages, stream = false, model) =>
    request("POST", "/v1/chat/completions", token, { messages, stream, model });
  return { token, cwd, close, complete, release };
}

const message = (role, content) => ({ role, content });

async function sessionReply(chat, messages, model) {
  const { choices } = await json(await chat.complete(messages, false, model));
  const assistant = choices[0].message;
  return { assistant, ...JSON.parse(assistant.content) };
}

async function conversationCount() {
  return (await json(await request("GET", "/health", control))).conversations;
}

async function waitForConversationCount(expected) {
  const deadline = Date.now() + 10000;
  while (await conversationCount() !== expected) {
    assert.ok(Date.now() < deadline, "Conversation count did not reach " + expected);
    await delay(20);
  }
}

function completionRequest(url, token, messages, stream, connection, headers = []) {
  const body = JSON.stringify({ messages, stream });
  return [
    "POST /v1/chat/completions HTTP/1.1",
    `Host: ${url.host}`,
    `Authorization: Bearer ${token}`,
    `Connection: ${connection}`,
    "Content-Type: application/json",
    `Content-Length: ${Buffer.byteLength(body)}`,
    ...headers, "", body
  ].join("\r\n");
}

async function enqueue(t, chat, messages, stream = false) {
  const marker = await conversation(t, "gated-echo");
  const url = new URL(process.env.ACPR_TEST_URL);
  const socket = createConnection({ host: url.hostname, port: Number(url.port) });
  t.after(() => socket.destroy());
  const chunks = [];
  socket.on("data", chunk => chunks.push(chunk));
  const closed = new Promise((resolve, reject) => {
    socket.once("close", () => resolve(Buffer.concat(chunks)));
    socket.once("error", reject);
  });
  closed.catch(() => {});

  socket.write(completionRequest(url, chat.token, messages, stream, "keep-alive") +
    completionRequest(url, marker.token, [message("user", "Signal queue barrier")], false, "close"));

  const deadline = Date.now() + 10000;
  while (!existsSync(path.join(marker.cwd, "queue-barrier"))) {
    assert.ok(Date.now() < deadline, "The pipelined request did not reach the marker agent");
    await delay(20);
  }
  return {
    disconnect: async () => {
      socket.end();
      await closed;
    },
    response: async () => {
      const bytes = await closed;
      const endOfHeaders = bytes.indexOf("\r\n\r\n");
      assert.ok(endOfHeaders >= 0, "Queued request did not return HTTP headers");
      const headers = bytes.subarray(0, endOfHeaders).toString();
      const length = Number(headers.match(/^content-length: (\d+)$/im)[1]);
      const start = endOfHeaders + 4;
      return {
        status: Number(headers.match(/^HTTP\/1\.1 (\d{3})/)[1]),
        body: JSON.parse(bytes.subarray(start, start + length).toString())
      };
    }
  };
}

test("the bridge control bearer stays out of conversation adapters and model probes", async (t) => {
  assert.equal((await request("GET", "/health", "legacy-injected")).status, 401);
  const chat = await conversation(t, "session");
  const reply = await sessionReply(chat, [message("user", "Check adapter environment")]);
  assert.equal(reply.hasControlToken, false);
  const query = new URLSearchParams({ cwd: path.dirname(agent), agentCommand: "node fake-agent.mjs" });
  const { data } = await json(await request("GET", `/v1/models?${query}`, control));
  assert.deepEqual(data.map(model => model.id), ["default", "model-a", "model-b"]);
});

test("named Claude receives native instructions for new, loaded, and reseeded sessions", async (t) => {
  for (const [agent, resumeSessionId] of [["claude", undefined], [" Claude ", "existing-session"]]) {
    const chat = await conversation(t, "session", { agent, agentCommand: null, resumeSessionId });
    const first = message("user", "First");
    const start = await sessionReply(chat, [message("system", "Original instructions"), first]);
    assert.equal(start.nativeSystemPrompt, "Original instructions");
    assert.equal(start.prompt, "First");
    if (resumeSessionId) assert.equal(start.sessionId, resumeSessionId);

    const fork = await sessionReply(chat, [
      message("system", "Edited instructions"), first, start.assistant, message("user", "Continue")
    ]);
    assert.notEqual(fork.sessionId, start.sessionId);
    assert.equal(fork.nativeSystemPrompt, "Edited instructions");
    assert.equal(fork.prompt, `Previous conversation:\nUser: First\n\nAssistant: ${start.assistant.content}\n\nContinue`);
  }
});

test("a custom command under the Claude label receives transcript instructions", async (t) => {
  const chat = await conversation(t, "session", { agent: "Claude" });
  const reply = await sessionReply(chat, [message("system", "Original instructions"), message("user", "First")]);
  assert.equal(reply.nativeSystemPrompt, null);
  assert.equal(reply.prompt, "System instructions:\nOriginal instructions\n\nFirst");
});

test("matching history keeps the session warm and edited history seeds a fresh session", async (t) => {
  const chat = await conversation(t, "session");
  const system = message("system", "Be concise.");
  const first = message("user", "Hello");
  const start = await sessionReply(chat, [system, first]);
  assert.ok(start.sessionId);
  assert.equal(start.prompt, "System instructions:\nBe concise.\n\nHello");

  const next = await sessionReply(chat, [system, first, start.assistant, message("user", "Continue")]);
  assert.equal(next.sessionId, start.sessionId);
  assert.equal(next.prompt, "Continue");

  const editedHistory = [
    system, first, start.assistant, message("user", "Continue"), message("assistant", "Edited reply")
  ];
  const latest = message("user", "Resume");
  const fork = await sessionReply(chat, [...editedHistory, latest]);
  assert.notEqual(fork.sessionId, start.sessionId);
  assert.equal(fork.prompt,
    `System instructions:\nBe concise.\n\nPrevious conversation:\nUser: Hello\n\nAssistant: ${start.assistant.content}\n\nUser: Continue\n\nAssistant: Edited reply\n\nResume`);

  const follow = await sessionReply(chat, [...editedHistory, latest, fork.assistant, message("user", "More")]);
  assert.equal(follow.sessionId, fork.sessionId);
  assert.equal(follow.prompt, "More");
});

test("changing only the system instructions also starts a fresh session", async (t) => {
  const chat = await conversation(t, "session");
  const first = message("user", "Hello");
  const start = await sessionReply(chat, [message("system", "Old instructions"), first]);
  const next = await sessionReply(chat, [
    message("system", "New instructions"), first, start.assistant, message("user", "Continue")
  ]);
  assert.notEqual(next.sessionId, start.sessionId);
  assert.equal(next.prompt,
    `System instructions:\nNew instructions\n\nPrevious conversation:\nUser: Hello\n\nAssistant: ${start.assistant.content}\n\nContinue`);
});

test("clearing the registered instructions reseeds from the current messages", async (t) => {
  const chat = await conversation(t, "session", { systemPrompt: "Old instructions" });
  const first = message("user", "Hello");
  const start = await sessionReply(chat, [message("system", "Old instructions"), first]);
  const next = await sessionReply(chat, [first, start.assistant, message("user", "Continue")]);
  assert.notEqual(next.sessionId, start.sessionId);
  assert.equal(next.prompt,
    `Previous conversation:\nUser: Hello\n\nAssistant: ${start.assistant.content}\n\nContinue`);
});

test("the agent uses the configured and selected models on fresh sessions", async (t) => {
  const chat = await conversation(t, "session", { model: "model-a" });
  const first = message("user", "Hello");
  const start = await sessionReply(chat, [first]);
  assert.equal(start.model, "model-a");
  const history = [first, start.assistant, message("user", "Continue")];
  const next = await sessionReply(chat, history, "model-b");
  assert.equal(next.sessionId, start.sessionId);
  assert.equal(next.model, "model-b");
  const fork = await sessionReply(chat, [
    message("developer", "New instructions"), ...history, next.assistant, message("user", "More")
  ], "model-b");
  assert.notEqual(fork.sessionId, next.sessionId);
  assert.equal(fork.model, "model-b");

  const restored = await sessionReply(chat, [
    message("developer", "New instructions"), ...history, next.assistant, message("user", "More"),
    fork.assistant, message("user", "Use the configured model")
  ]);
  assert.equal(restored.sessionId, fork.sessionId);
  assert.equal(restored.model, "model-a");
});

test("model rejection returns a typed error and preserves the warm session", async (t) => {
  const chat = await conversation(t, "session", { model: "model-a" });
  const first = message("user", "Hello");
  const start = await sessionReply(chat, [first]);
  const history = [first, start.assistant, message("user", "Continue")];
  for (const stream of [false, true]) {
    const rejected = await chat.complete(history, stream, "unavailable");
    assert.equal(rejected.status, 500);
    assert.equal((await rejected.json()).error.type, "acpr_error_agent");
  }
  const retry = await sessionReply(chat, history);
  assert.equal(retry.sessionId, start.sessionId);
  assert.equal(retry.model, "model-a");
  assert.equal(retry.prompt, "Continue");
});

test("retrying the first resumed turn preserves the session and its unsubmitted seed", async (t) => {
  const resumeSessionId = "existing-session";
  const chat = await conversation(t, "session", { resumeSessionId, model: "unavailable" });
  const history = [message("system", "Be concise."), message("user", "Continue")];
  for (const stream of [true, false]) {
    const rejected = await chat.complete(history, stream);
    assert.equal(rejected.status, 500);
    assert.equal((await rejected.json()).error.type, "acpr_error_agent");
  }
  const reply = await sessionReply(chat, history, "model-a");
  assert.equal(reply.sessionId, resumeSessionId);
  assert.equal(reply.model, "model-a");
  assert.equal(reply.prompt, "System instructions:\nBe concise.\n\nContinue");
});

test("replacing a prepared resume handle keeps the shared backend session open", async (t) => {
  const resumeSessionId = "existing-session";
  const chat = await conversation(t, "shared-session", { resumeSessionId, model: "unavailable" });
  const first = message("user", "Continue");
  const original = message("system", "Original instructions");
  const edited = message("system", "Edited instructions");
  const closed = path.join(chat.cwd, "closed-session");

  for (const system of [original, edited]) {
    const rejected = await chat.complete([system, first]);
    assert.equal(rejected.status, 500);
    assert.equal((await rejected.json()).error.type, "acpr_error_agent");
    assert.equal(existsSync(closed), false);
  }

  const reply = await sessionReply(chat, [edited, first], "model-a");
  assert.equal(reply.sessionId, resumeSessionId);
  assert.equal(reply.prompt, "System instructions:\nEdited instructions\n\nContinue");
  assert.equal(existsSync(closed), false);
  const next = await sessionReply(chat, [edited, first, reply.assistant, message("user", "Next")], "model-a");
  assert.equal(next.sessionId, resumeSessionId);
  assert.equal(next.prompt, "Next");

  assert.equal((await chat.close()).deleted, true);
  assert.equal(await readFile(closed, "utf8"), resumeSessionId);
});

test("a rejected fork preserves the committed resumed session", async (t) => {
  const resumeSessionId = "existing-session";
  const chat = await conversation(t, "session", { resumeSessionId, model: "model-a" });
  const system = message("system", "Original instructions");
  const first = message("user", "First");
  const start = await sessionReply(chat, [system, first]);
  const history = [first, start.assistant, message("user", "Continue")];
  for (const stream of [false, true]) {
    const rejected = await chat.complete([
      message("system", "Edited instructions"), ...history
    ], stream, "unavailable");
    assert.equal(rejected.status, 500);
    assert.equal((await rejected.json()).error.type, "acpr_error_agent");
  }
  const retry = await sessionReply(chat, [system, ...history]);
  assert.equal(retry.sessionId, resumeSessionId);
  assert.equal(retry.model, "model-a");
  assert.equal(retry.prompt, "Continue");
});

async function waitForAgentExit(chat) {
  const marker = path.join(chat.cwd, "fail-next-load");
  const deadline = Date.now() + 5000;
  while (!existsSync(marker) && Date.now() < deadline) await delay(20);
  const pid = Number(await readFile(marker, "utf8"));
  assert.ok(Number.isSafeInteger(pid) && pid > 0, "Expected a positive agent PID");
  let disconnected = false;
  while (!disconnected && Date.now() < deadline) {
    try {
      process.kill(pid, 0);
      await delay(20);
    } catch (err) {
      assert.equal(err.code, "ESRCH");
      disconnected = true;
    }
  }
  assert.ok(disconnected);
}

for (const configured of [true, false]) {
  test(`an explicit ${configured ? "configured" : "request"} model matching the initial model survives reload`, async (t) => {
    const chat = await conversation(t, "model-reload", configured ? { model: "model-a" } : {});
    const requestedModel = configured ? undefined : "model-a";
    const first = message("user", "Disconnect after this turn");
    const start = await sessionReply(chat, [first], requestedModel);
    assert.equal(start.model, "model-a");
    await waitForAgentExit(chat);

    const response = await json(await chat.complete([
      first, start.assistant, message("user", "Continue")
    ], false, requestedModel));
    const reply = JSON.parse(response.choices[0].message.content);
    assert.equal(reply.sessionId, start.sessionId);
    assert.equal(reply.prompt, "Continue");
    assert.equal(reply.model, "model-a");
    assert.equal(response.model, "model-a");
  });
}

async function completionAnswerForModel(response, stream, model) {
  if (!stream) {
    const completion = await json(response);
    assert.equal(completion.model, model);
    return completion.choices[0].message.content;
  }
  assert.equal(response.status, 200);
  const frames = (await response.text()).split("\n\n");
  assert.equal(frames.pop(), "");
  assert.equal(frames.pop(), "data: [DONE]");
  const chunks = frames.map(frame => JSON.parse(frame.slice(6)));
  for (const chunk of chunks) assert.equal(chunk.model, model);
  return chunks.map(chunk => chunk.choices[0].delta.content ?? "").join("");
}

for (const stream of [false, true]) {
  test(`a reloaded adapter's default model is reported and restored in ${stream ? "SSE" : "JSON"}`, async (t) => {
    const chat = await conversation(t, "model-reload");
    const first = message("user", "Disconnect after this turn");
    const start = await sessionReply(chat, [first]);
    assert.equal(start.model, "model-a");
    await waitForAgentExit(chat);

    const history = [first, start.assistant, message("user", "Continue")];
    const answer = await completionAnswerForModel(await chat.complete(history, stream), stream, "model-b");
    const reply = JSON.parse(answer);
    assert.equal(reply.model, "model-b");
    assert.equal(reply.sessionId, start.sessionId);
    assert.equal(reply.prompt, "Continue");

    history.push(message("assistant", answer), message("user", "Override"));
    const override = await sessionReply(chat, history, "model-a");
    assert.equal(override.model, "model-a");
    history.push(override.assistant, message("user", "Restore"));
    const restored = JSON.parse(await completionAnswerForModel(await chat.complete(history, stream), stream, "model-b"));
    assert.equal(restored.sessionId, start.sessionId);
    assert.equal(restored.prompt, "Restore");
    assert.equal(restored.model, "model-b");
  });
}

async function expectInterruptedAnswer(chat, messages) {
  const failed = await chat.complete([...messages, message("user", "Fail after partial output")], true);
  const reader = failed.body.getReader();
  try {
    assert.equal(failed.status, 200);
    const event = await readFirstSseEvent(reader);
    assert.equal(event.choices[0].delta.content, "Partial answer.");
  } finally {
    await chat.release("release-failure");
  }
  await assert.rejects(async () => {
    while (!(await reader.read()).done) {}
  }, { name: "TypeError" });
}

async function agentStarts(chat) {
  return (await readFile(path.join(chat.cwd, "agent-starts"), "utf8")).trim().split("\n").length;
}

for (const [mode, reason, model] of [
  ["local-session", /agent does not support session\/resume or session\/load/],
  ["local-session", /agent does not support session\/resume or session\/load/, "model-b"],
  ["missing-session", /Session ".+" not found/],
  ["missing-session", /Session ".+" not found/, "model-b"]
]) {
  test(`a ${mode} chat reseeds after continuity fails during ${model ? "model selection" : "prompt setup"}`, async (t) => {
    const chat = await conversation(t, mode);
    const first = message("user", "Disconnect after this turn");
    const start = await sessionReply(chat, [first]);
    await waitForAgentExit(chat);

    const history = [first, start.assistant, message("user", "Continue")];
    const failed = await chat.complete(history, true, model);
    assert.equal(failed.status, 500);
    const { error } = await failed.json();
    assert.match(error.message, reason);
    if (mode === "missing-session") assert.ok(error.message.includes(`Session "${start.sessionId}" not found`));
    assert.equal(error.code, undefined);

    const retry = await sessionReply(chat, history, model);
    assert.equal(await agentStarts(chat), 3);
    assert.notEqual(retry.sessionId, start.sessionId);
    assert.equal(retry.prompt,
      `Previous conversation:\nUser: Disconnect after this turn\n\nAssistant: ${start.assistant.content}\n\nContinue`);
    assert.equal(retry.model, model ?? "default");
  });
}

test("closing a confirmed-lost local session does not reopen its adapter", async (t) => {
  const chat = await conversation(t, "missing-session");
  const first = message("user", "Disconnect after this turn");
  const start = await sessionReply(chat, [first]);
  await waitForAgentExit(chat);

  const failed = await chat.complete([first, start.assistant, message("user", "Continue")]);
  assert.equal(failed.status, 500);
  assert.ok((await failed.json()).error.message.includes(`Session "${start.sessionId}" not found`));
  assert.equal((await chat.close()).deleted, true);
  assert.equal(await agentStarts(chat), 2);
});

test("warm model selection reseeds after an explicit missing-session reply", async (t) => {
  const chat = await conversation(t, "missing-session");
  const first = message("user", "Invalidate native session");
  const start = await sessionReply(chat, [first]);
  const history = [first, start.assistant, message("user", "Continue")];
  const failed = await chat.complete(history, false, "model-b");
  assert.equal(failed.status, 500);
  const { error } = await failed.json();
  assert.ok(error.message.includes(`Session "${start.sessionId}" not found`));
  assert.equal(await agentStarts(chat), 1);

  const retry = await sessionReply(chat, history, "model-b");
  assert.notEqual(retry.sessionId, start.sessionId);
  assert.equal(retry.model, "model-b");
  assert.equal(retry.prompt,
    `Previous conversation:\nUser: Invalidate native session\n\nAssistant: ${start.assistant.content}\n\nContinue`);
  assert.equal(await agentStarts(chat), 2);
});

for (const [mode, reason, stream, resumeSessionId] of [
  ["ended-session", /The Claude Agent session has ended/, false],
  ["evicted-session", /Session not found/, true, "existing-session"]
]) {
  test(`warm model selection reconnects after an ${mode} control reply`, async (t) => {
    const chat = await conversation(t, mode, { resumeSessionId, model: "model-a" });
    const first = message("user", "Invalidate native session");
    const start = await sessionReply(chat, [first]);
    assert.equal(start.model, "model-a");
    const history = [first, start.assistant, message("user", "Continue")];
    const failed = await chat.complete(history, stream, "model-b");
    assert.equal(failed.status, 500);
    const { error } = await failed.json();
    assert.match(error.message, /Failed session\/set_config_option/);
    assert.match(error.message, reason);
    assert.equal(error.type, "acpr_error_agent");
    assert.equal(error.code, undefined);

    const retry = await sessionReply(chat, history, "model-b");
    assert.equal(retry.sessionId, start.sessionId);
    assert.equal(retry.model, "model-b");
    assert.equal(retry.prompt, "Continue");
    assert.equal(existsSync(path.join(chat.cwd, "closed-session")), false);
  });
}

test("a definitive reload failure does not replace a borrowed session", async (t) => {
  const chat = await conversation(t, "missing-session", { resumeSessionId: "existing-session" });
  const first = message("user", "Disconnect after this turn");
  const start = await sessionReply(chat, [first]);
  await waitForAgentExit(chat);

  const history = [first, start.assistant, message("user", "Continue")];
  for (const stream of [false, true]) {
    const failed = await chat.complete(history, stream);
    assert.equal(failed.status, 500);
    const { error } = await failed.json();
    assert.ok(error.message.includes(`Session "${start.sessionId}" not found`));
    assert.equal(error.code, undefined);
  }
});

for (const [mode, resumeSessionId, model] of [
  ["session", undefined, undefined], ["session", undefined, "model-b"],
  ["session", "existing-session", undefined],
  ["ambiguous-session", undefined, undefined], ["ambiguous-session", undefined, "model-b"],
  ["ambiguous-session", "existing-session", undefined], ["ambiguous-session", "existing-session", "model-b"]
]) {
  const sessionType = resumeSessionId ? "borrowed" : "local";
  const operation = model ? "model selection" : "prompt setup";
  test(`a ${sessionType} session survives a ${mode} error during ${operation}`, async (t) => {
    const chat = await conversation(t, mode, { resumeSessionId });
    const first = message("user", "Disconnect after this turn");
    const start = await sessionReply(chat, [first]);
    await waitForAgentExit(chat);
    const history = [first, start.assistant, message("user", "Continue")];
    const failed = await chat.complete(history, false, model);
    assert.equal(failed.status, 500);
    const { error } = await failed.json();
    const reason = mode === "ambiguous-session" ? `Resource not found: ${start.sessionId}` : "Simulated failure while reloading";
    assert.ok(error.message.includes(reason));
    assert.equal(error.type, "acpr_error_agent");
    assert.equal(error.code, undefined);
    const retry = await sessionReply(chat, history, model);
    assert.equal(retry.sessionId, start.sessionId);
    assert.equal(retry.prompt, "Continue");
    assert.equal(retry.model, model ?? "default");
  });
}

for (const stream of [false, true]) {
  test(`a submitted ${stream ? "SSE" : "JSON"} fork failure preserves the resumed session`, async (t) => {
    const resumeSessionId = "existing-session";
    const chat = await conversation(t, "session", { resumeSessionId });
    const system = message("system", "Original instructions");
    const first = message("user", "First");
    const start = await sessionReply(chat, [system, first]);
    const history = [message("system", "Edited instructions"), first, start.assistant];
    if (stream) {
      await expectInterruptedAnswer(chat, history);
    } else {
      const failed = await chat.complete([...history, message("user", "Fail this turn")]);
      assert.equal(failed.status, 500);
      assert.match((await failed.json()).error.message, /Simulated fake agent error/);
    }
    const retry = await sessionReply(chat, [system, first, start.assistant, message("user", "Continue")]);
    assert.equal(retry.sessionId, resumeSessionId);
    assert.equal(retry.prompt, "Continue");
  });
}

for (const stream of [false, true]) {
  test(`a failed submitted ${stream ? "SSE" : "JSON"} turn requires an explicit restart of a resumed chat`, async (t) => {
    const chat = await conversation(t, "session", { resumeSessionId: "existing-session" });
    const first = message("user", "First");
    const start = await sessionReply(chat, [first]);
    const history = [first, start.assistant];
    if (stream) {
      await expectInterruptedAnswer(chat, history);
    } else {
      const failed = await chat.complete([...history, message("user", "Fail this turn")]);
      assert.equal(failed.status, 500);
      const { error } = await failed.json();
      assert.equal(error.type, "acpr_error_agent");
      assert.equal(error.code, "acpr_restart_required");
      assert.match(error.message, /Start a new chat/);
    }

    const blocked = await chat.complete([...history, message("user", "Retry")], stream);
    assert.equal(blocked.status, 500);
    const retryError = (await blocked.json()).error;
    assert.equal(retryError.code, "acpr_restart_required");
    assert.match(retryError.message, /Start a new chat/);
  });
}

test("a resumed streaming failure before any output returns the restart message over HTTP", async (t) => {
  const chat = await conversation(t, "session", { resumeSessionId: "existing-session" });
  const failed = await chat.complete([message("user", "Fail without output")], true);
  assert.equal(failed.status, 500);
  const { error } = await failed.json();
  assert.equal(error.code, "acpr_restart_required");
  assert.match(error.message, /Start a new chat/);
});

for (const [stream, fork] of [[false, false], [true, false], [false, true], [true, true]]) {
  test(`disconnecting a submitted ${stream ? "SSE" : "JSON"} ${fork ? "fork" : "resumed turn"} leaves it uncommitted`, async (t) => {
    const chat = await conversation(t, "session", { resumeSessionId: "existing-session" });
    const first = message("user", "First");
    const start = await sessionReply(chat, [first]);
    const history = [first, start.assistant];
    const messages = [...history, message("user", "Hold original async")];
    if (fork) messages.unshift(message("system", "Fork instructions"));
    const client = httpRequest(new URL("/v1/chat/completions", process.env.ACPR_TEST_URL), {
      method: "POST",
      headers: { Authorization: `Bearer ${chat.token}`, "Content-Type": "application/json" }
    });
    client.on("error", () => {});
    client.on("response", response => response.resume());
    const connected = once(client, "socket");
    client.end(JSON.stringify({ messages, stream }));
    const [socket] = await connected;
    try {
      const deadline = Date.now() + 10000;
      while (!existsSync(path.join(chat.cwd, "async-turn-held"))) {
        assert.ok(Date.now() < deadline, "Agent did not receive the prompt");
        await delay(20);
      }
      const disconnected = once(socket, "close");
      socket.end();
      await disconnected;
    } finally {
      socket.destroy();
      await chat.release();
    }

    const retry = [...history, message("user", "Retry")];
    if (fork) {
      const reply = await sessionReply(chat, retry);
      assert.equal(reply.sessionId, start.sessionId);
      assert.equal(reply.prompt, "Retry");
    } else {
      const blocked = await chat.complete(retry, stream);
      assert.equal(blocked.status, 500);
      const { error } = await blocked.json();
      assert.equal(error.code, "acpr_restart_required");
      assert.match(error.message, /Start a new chat/);
    }
  });
}

for (const stream of [false, true]) {
  const format = stream ? "sse" : "json";
  test(`a ${format.toUpperCase()} response closed after end and before finish stays uncommitted`, async (t) => {
    const held = await conversation(t, "gated-echo");
    const chat = await conversation(t, "session", { resumeSessionId: "existing-session" });
    const first = message("user", "First");
    const start = await sessionReply(chat, [first]);
    const history = [first, start.assistant];
    const url = new URL(process.env.ACPR_TEST_URL);
    const socket = createConnection({ host: url.hostname, port: Number(url.port) });
    try {
      socket.write(completionRequest(url, held.token, [first], true, "keep-alive") +
        completionRequest(url, chat.token, [...history, message("user", "Unflushed")], stream, "close", [
          `X-ACPR-Test-Response-Gate: ${format}`
        ]));
      const pending = path.join(process.env.ACPR_TEST_DIR, `${format}-response-pending`);
      const deadline = Date.now() + 10000;
      while (!existsSync(pending)) {
        assert.ok(Date.now() < deadline, "Response did not end behind the held response");
        await delay(20);
      }
      const disconnected = once(socket, "close");
      socket.destroy();
      await disconnected;

      const response = await chat.complete([...history, message("user", "Retry")], stream);
      assert.equal(response.status, 500);
      assert.equal((await response.json()).error.code, "acpr_restart_required");
    } finally {
      socket.destroy();
      await held.release();
    }
  });
}

test("overlapping completions commit in order", async (t) => {
  const chat = await conversation(t, "gated-echo");
  const first = message("user", "First");
  const stream = await chat.complete([first], true);
  const history = [first, message("assistant", "Echo: First"), message("user", "Second")];
  const waiting = await enqueue(t, chat, history);
  await chat.release();
  assert.match(await stream.text(), /"content":"Echo: First"/);
  const second = await waiting.response();
  assert.equal(second.status, 200);
  assert.equal(second.body.choices[0].message.content, "Echo: Second");
});

test("closing a conversation skips queued prompts and lets the active stream finish", async (t) => {
  const chat = await conversation(t, "gated-echo", { cwdIsTemp: true });
  const stream = await chat.complete([message("user", "First")], true);
  const waiting = await enqueue(t, chat, [message("user", "Do not run")], true);
  const count = await conversationCount();
  const closed = chat.close();
  await waitForConversationCount(count - 1);
  await chat.release();
  assert.match(await stream.text(), /"content":"Echo: First"/);
  const rejected = await waiting.response();
  assert.equal(rejected.status, 401);
  assert.equal(rejected.body.error.message, "Conversation is closed");
  assert.equal((await closed).deleted, true);
  assert.equal(existsSync(chat.cwd), false);
});

for (const failed of [false, true]) {
  test(`DELETE interrupts stalled retirement after a ${failed ? "failed" : "successful"} fork`, { timeout: 15000 }, async (t) => {
    const chat = await conversation(t, "stalled-retirement", { cwdIsTemp: true });
    const first = message("user", "First");
    const start = await sessionReply(chat, [first]);
    const fork = [message("system", "New instructions"), first, start.assistant];
    if (failed) {
      const response = await chat.complete([...fork, message("user", "Fail this turn")]);
      assert.equal(response.status, 500);
      assert.match((await response.json()).error.message, /Simulated fake agent error/);
    } else {
      const reply = await sessionReply(chat, [...fork, message("user", "Continue")]);
      assert.notEqual(reply.sessionId, start.sessionId);
    }

    const marker = path.join(chat.cwd, "retirement-held");
    const deadline = Date.now() + 10000;
    while (!existsSync(marker)) {
      assert.ok(Date.now() < deadline, "Agent did not receive the retirement request");
      await delay(20);
    }
    const { sessionId, pid } = JSON.parse(await readFile(marker, "utf8"));
    assert.equal(sessionId === start.sessionId, !failed);
    assert.equal((await chat.close()).deleted, true);
    assert.throws(() => process.kill(pid, 0), { code: "ESRCH" });
    assert.equal(existsSync(chat.cwd), false);
  });
}

for (const closeFirst of [false, true]) {
  test(`close cleans up a stalled turn when the client disconnects ${closeFirst ? "after" : "before"} DELETE`,
    { timeout: 15000 }, async (t) => {
      const chat = await conversation(t, "hold-turn", { cwdIsTemp: true });
      const response = await new Promise((resolve, reject) => {
        const client = httpRequest(new URL("/v1/chat/completions", process.env.ACPR_TEST_URL), {
          method: "POST",
          headers: { Authorization: `Bearer ${chat.token}`, "Content-Type": "application/json" }
        }, resolve);
        client.once("error", reject);
        client.end(JSON.stringify({ messages: [message("user", "Hold")], stream: true }));
      });
      const socket = response.socket;
      t.after(() => socket.destroy());
      const first = await readFirstSseEvent(Readable.toWeb(response).getReader());
      const pid = Number(first.choices[0].delta.reasoning_content.match(/PID (\d+)$/)[1]);
      const count = await conversationCount();
      let closing;
      if (closeFirst) {
        closing = chat.close();
        await waitForConversationCount(count - 1);
      }

      const disconnected = once(socket, "close");
      socket.end();
      await disconnected;
      if (!closing) closing = chat.close();

      assert.equal((await closing).deleted, true);
      assert.throws(() => process.kill(pid, 0), { code: "ESRCH" });
      assert.equal(existsSync(chat.cwd), false);
    });
}

for (const [mode, model] of [["gated-new", undefined], ["gated-model", "model-b"]]) {
  test(`a disconnect during ${model ? "model selection" : "session creation"} prevents prompt submission`, async (t) => {
    const chat = await conversation(t, mode);
    const payload = JSON.stringify({
      messages: [message("user", "Abandoned during setup")],
      stream: Boolean(model),
      model
    });
    const client = httpRequest(new URL("/v1/chat/completions", process.env.ACPR_TEST_URL), {
      method: "POST",
      headers: { Authorization: `Bearer ${chat.token}`, "Content-Type": "application/json" }
    });
    client.on("error", () => {});
    const connected = once(client, "socket");
    client.end(payload);
    const [socket] = await connected;
    try {
      const deadline = Date.now() + 10000;
      while (!existsSync(path.join(chat.cwd, "setup-held"))) {
        assert.ok(Date.now() < deadline, "Agent did not reach the setup gate");
        await delay(20);
      }
      const disconnected = once(socket, "close");
      socket.end();
      await disconnected;
    } finally {
      socket.destroy();
      await chat.release("release-setup");
    }

    const completion = await json(await chat.complete([message("user", "Still connected")]));
    const answer = completion.choices[0].message.content;
    if (model) {
      const reply = JSON.parse(answer);
      assert.equal(completion.model, "model-a");
      assert.equal(reply.model, "model-a");
      assert.equal(reply.prompt, "Still connected");
    } else {
      assert.equal(answer, "Echo: Still connected");
    }
    assert.equal(existsSync(path.join(chat.cwd, "abandoned-prompt")), false);
  });
}

test("a disconnected queued completion leaves the active history intact", async (t) => {
  const chat = await conversation(t, "gated-echo");
  const first = message("user", "First");
  const stream = await chat.complete([first], true);
  const waiting = await enqueue(t, chat, [message("user", "Abandoned fork")]);
  await waiting.disconnect();
  await chat.release();
  assert.match(await stream.text(), /"content":"Echo: First"/);
  const { choices } = await json(await chat.complete([
    first, message("assistant", "Echo: First"), message("user", "Continue")
  ]));
  assert.equal(choices[0].message.content, "Echo: Continue");
});

for (const stream of [false, true]) {
  test(`retry recovers committed history after a failed ${stream ? "forked SSE" : "warm JSON"} turn`, async (t) => {
    const chat = await conversation(t, "session");
    const system = message("system", "Original");
    const first = message("user", "Hello");
    const start = await sessionReply(chat, [system, first]);
    const failedSystem = stream ? message("system", "Changed") : system;
    const history = [failedSystem, first, start.assistant];
    if (stream) {
      await expectInterruptedAnswer(chat, history);
    } else {
      const failed = await chat.complete([...history, message("user", "Fail this turn")]);
      assert.equal(failed.status, 500);
      assert.equal((await failed.json()).error.type, "acpr_error_agent");
    }
    const retry = await sessionReply(chat, [system, first, start.assistant, message("user", "Retry")]);
    if (stream) {
      assert.equal(retry.sessionId, start.sessionId);
      assert.equal(retry.prompt, "Retry");
    } else {
      assert.notEqual(retry.sessionId, start.sessionId);
      assert.equal(retry.prompt,
        `System instructions:\nOriginal\n\nPrevious conversation:\nUser: Hello\n\nAssistant: ${start.assistant.content}\n\nRetry`);
    }
  });
}

test("SSE sends thinking and answer deltas, then a stop chunk and DONE", async (t) => {
  const chat = await conversation(t, "echo");
  const response = await chat.complete([message("user", "Stream me")], true);
  assert.equal(response.status, 200);
  assert.match(response.headers.get("content-type"), /^text\/event-stream\b/);
  const frames = (await response.text()).split("\n\n");
  assert.equal(frames.pop(), "");
  assert.equal(frames.pop(), "data: [DONE]");
  const chunks = frames.map(frame => {
    assert.ok(frame.startsWith("data: "));
    const chunk = JSON.parse(frame.slice(6));
    assert.equal(chunk.object, "chat.completion.chunk");
    return chunk.choices[0];
  });
  assert.deepEqual(chunks.map(chunk => chunk.delta), [
    { role: "assistant", reasoning_content: "Considering prompt." },
    { content: "Echo: Stream me" },
    {}
  ]);
  assert.deepEqual(chunks.map(chunk => chunk.finish_reason), [null, null, "stop"]);
});

test("the default policy declines reads and disables filesystem and terminal capabilities", async (t) => {
  const chat = await conversation(t, "permission");
  const { choices } = await json(await chat.complete([message("user", "Check permissions")]));
  const { clientCapabilities, outcome } = JSON.parse(choices[0].message.content);
  assert.equal(outcome.outcome, "selected");
  assert.equal(outcome.optionId, "deny");
  assert.ok(!clientCapabilities.fs?.readTextFile);
  assert.ok(!clientCapabilities.fs?.writeTextFile);
  assert.ok(!clientCapabilities.terminal);
});

test("closing revokes the token and removes only the conversation-owned directory", async (t) => {
  const owned = await conversation(t, "echo", { cwdIsTemp: true });
  const project = await conversation(t, "echo");
  const prompt = [message("user", "Hello")];
  await json(await owned.complete(prompt));
  assert.equal((await owned.close()).deleted, true);
  assert.equal((await owned.close()).deleted, false);
  assert.equal((await owned.complete(prompt)).status, 401);
  assert.equal((await json(await request("GET", "/health", control))).conversations, 1);
  assert.equal(existsSync(owned.cwd), false);

  await json(await project.complete(prompt));
  await project.close();
  assert.ok(existsSync(project.cwd));
});
