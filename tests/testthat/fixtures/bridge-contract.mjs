import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { mkdtemp } from "node:fs/promises";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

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

async function conversation(t, mode, cwdIsTemp = false) {
  const cwd = await mkdtemp(path.join(process.env.ACPR_TEST_DIR, "chat-"));
  const { id, token } = await json(await request("POST", "/v1/conversations", control, {
    agent: "fake",
    agentCommand: [process.execPath, agent],
    agentEnv: { FAKE_AGENT_MODE: mode },
    cwd,
    cwdIsTemp
  }));
  const close = async () => json(await request("DELETE", `/v1/conversations/${id}`, control));
  t.after(close);
  const complete = (messages, stream = false) =>
    request("POST", "/v1/chat/completions", token, { messages, stream });
  return { cwd, close, complete };
}

const message = (role, content) => ({ role, content });

async function sessionReply(chat, messages) {
  const { choices } = await json(await chat.complete(messages));
  const assistant = choices[0].message;
  return { assistant, ...JSON.parse(assistant.content) };
}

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
    system, first, start.assistant, message("user", "Edited question"), message("assistant", "Edited reply")
  ];
  const latest = message("user", "Resume");
  const fork = await sessionReply(chat, [...editedHistory, latest]);
  assert.notEqual(fork.sessionId, start.sessionId);
  assert.equal(fork.prompt,
    `System instructions:\nBe concise.\n\nPrevious conversation:\nUser: Hello\n\nAssistant: ${start.assistant.content}\n\nUser: Edited question\n\nAssistant: Edited reply\n\nResume`);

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
  const owned = await conversation(t, "echo", true);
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
