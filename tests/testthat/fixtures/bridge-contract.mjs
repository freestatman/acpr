import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { mkdtemp, readFile } from "node:fs/promises";
import path from "node:path";
import test from "node:test";
import { setTimeout as delay } from "node:timers/promises";
import { fileURLToPath } from "node:url";

const control = process.env.ACPR_TEST_TOKEN;
const agent = fileURLToPath(new URL("fake-agent.mjs", import.meta.url));

function request(method, endpoint, token, body, signal) {
  return fetch(new URL(endpoint, process.env.ACPR_TEST_URL), {
    method,
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
    body: JSON.stringify(body),
    signal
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
  t.after(close);
  const complete = (messages, stream = false, model, signal) =>
    request("POST", "/v1/chat/completions", token, { messages, stream, model }, signal);
  return { cwd, close, complete };
}

const message = (role, content) => ({ role, content });

async function sessionReply(chat, messages, model) {
  const { choices } = await json(await chat.complete(messages, false, model));
  const assistant = choices[0].message;
  return { assistant, ...JSON.parse(assistant.content) };
}

test("the bridge control bearer stays out of conversation adapters and model probes", async (t) => {
  const chat = await conversation(t, "session");
  const reply = await sessionReply(chat, [message("user", "Check adapter environment")]);
  assert.equal(reply.hasControlToken, false);
  const query = new URLSearchParams({ cwd: path.dirname(agent), agentCommand: "node fake-agent.mjs" });
  const { data } = await json(await request("GET", `/v1/models?${query}`, control));
  assert.deepEqual(data.map(model => model.id), ["default", "model-a", "model-b"]);
});

test("named Claude receives native instructions for new, loaded, and reseeded sessions", async (t) => {
  for (const resumeSessionId of [undefined, "existing-session"]) {
    const chat = await conversation(t, "session", { agent: "claude", resumeSessionId });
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

test("a resumed chat can retry after the connection fails before submission", async (t) => {
  const resumeSessionId = "existing-session";
  const chat = await conversation(t, "session", { resumeSessionId });
  const first = message("user", "Disconnect after this turn");
  const start = await sessionReply(chat, [first]);
  const marker = path.join(chat.cwd, "fail-next-load");
  const deadline = Date.now() + 5000;
  while (!existsSync(marker) && Date.now() < deadline) await delay(20);
  const pid = Number(await readFile(marker, "utf8"));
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
  const history = [first, start.assistant, message("user", "Continue")];
  const failed = await chat.complete(history);
  assert.equal(failed.status, 500);
  const { error } = await failed.json();
  assert.match(error.message, /Simulated failure while reloading/);
  assert.equal(error.type, "acpr_error_agent");
  assert.equal(error.code, undefined);
  const retry = await sessionReply(chat, history);
  assert.equal(retry.sessionId, resumeSessionId);
  assert.equal(retry.prompt, "Continue");
});

for (const stream of [false, true]) {
  test(`a submitted ${stream ? "SSE" : "JSON"} fork failure preserves the resumed session`, async (t) => {
    const resumeSessionId = "existing-session";
    const chat = await conversation(t, "session", { resumeSessionId });
    const system = message("system", "Original instructions");
    const first = message("user", "First");
    const start = await sessionReply(chat, [system, first]);
    const failed = await chat.complete([
      message("system", "Edited instructions"), first, start.assistant, message("user", "Fail this turn")
    ], stream);
    assert.equal(failed.status, stream ? 200 : 500);
    assert.match(await failed.text(), /Simulated fake agent error/);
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
    const failed = await chat.complete([...history, message("user", "Fail this turn")], stream);
    assert.equal(failed.status, stream ? 200 : 500);
    const payload = await failed.text();
    if (stream) {
      assert.match(payload, /"content":"Partial answer\."/);
      assert.doesNotMatch(payload, /"finish_reason":"stop"/);
    }
    const error = stream
      ? payload.split("\n\n")
        .filter(frame => frame.startsWith("data: {"))
        .map(frame => JSON.parse(frame.slice(6)))
        .find(frame => frame.error).error
      : JSON.parse(payload).error;
    assert.equal(error.type, "acpr_error_agent");
    assert.equal(error.code, "acpr_restart_required");

    const blocked = await chat.complete([...history, message("user", "Retry")], stream);
    assert.equal(blocked.status, 500);
    const retryError = (await blocked.json()).error;
    assert.equal(retryError.code, "acpr_restart_required");
    assert.match(retryError.message, /Start a new chat/);
  });
}

test("overlapping completions commit in order and close drains the active stream", async (t) => {
  const chat = await conversation(t, "slow-echo", { cwdIsTemp: true });
  const first = message("user", "First");
  const stream = await chat.complete([first], true);
  const history = [first, message("assistant", "Echo: First"), message("user", "Second")];
  const next = chat.complete(history, true);
  const firstBody = await stream.text();
  assert.match(firstBody, /"content":"Echo: First"/);
  const secondStream = await next;
  const closed = chat.close();
  assert.match(await secondStream.text(), /"content":"Echo: Second"/);
  assert.equal((await closed).deleted, true);
  assert.equal(existsSync(chat.cwd), false);
});

test("closing a conversation skips queued prompts and lets the active stream finish", async (t) => {
  const chat = await conversation(t, "slow-echo", { cwdIsTemp: true });
  const stream = await chat.complete([message("user", "First")], true);
  const waiting = chat.complete([message("user", "Do not run")], true);
  await delay(50);
  const closed = chat.close();
  assert.match(await stream.text(), /"content":"Echo: First"/);
  const rejected = await waiting;
  assert.equal(rejected.status, 401);
  assert.equal((await rejected.json()).error.message, "Conversation is closed");
  assert.equal((await closed).deleted, true);
  assert.equal(existsSync(chat.cwd), false);
});

test("a disconnected queued completion leaves the active history intact", async (t) => {
  const chat = await conversation(t, "slow-echo");
  const first = message("user", "First");
  const stream = await chat.complete([first], true);
  const controller = new AbortController();
  const abandoned = assert.rejects(
    chat.complete([message("user", "Abandoned fork")], false, undefined, controller.signal),
    { name: "AbortError" }
  );
  await delay(50);
  controller.abort();
  await abandoned;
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
    const failed = await chat.complete([
      failedSystem, first, start.assistant, message("user", "Fail this turn")
    ], stream);
    if (stream) {
      assert.equal(failed.status, 200);
      assert.match(await failed.text(), /"type":"acpr_error_agent"/);
    } else {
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
