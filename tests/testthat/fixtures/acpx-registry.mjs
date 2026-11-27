import { channel } from "node:diagnostics_channel";
import { appendFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const runtime = await import(pathToFileURL(process.env.ACPR_TEST_ACPX_RUNTIME).href);
const fakeAgent = fileURLToPath(new URL("fake-agent.mjs", import.meta.url));

const admissionFile = process.env.ACPR_TEST_CLONE_ADMISSION_FILE;
const responseGateDir = process.env.ACPR_TEST_RESPONSE_GATE_DIR;
if (responseGateDir) {
  channel("http.server.request.start").subscribe(({ request, response }) => {
    const gate = request.headers["x-acpr-test-response-gate"];
    if (gate !== "json" && gate !== "sse") return;
    const end = response.end;
    response.end = function(...args) {
      const result = end.apply(this, args);
      if (this.writableEnded && !this.writableFinished) {
        writeFileSync(path.join(responseGateDir, `${gate}-response-pending`), "");
      }
      return result;
    };
  });
}

if (admissionFile) {
  channel("http.server.request.start").subscribe(({ request, response }) => {
    if (request.method !== "POST" || request.url !== "/v1/chat/completions") return;
    const chunks = [];
    request.on("data", chunk => chunks.push(chunk));
    request.once("end", () => {
      const payload = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      const content = payload.messages.at(-1)?.content;
      const text = Array.isArray(content) ? content.map(part => part.text).join("") : content;
      if (text !== "Continue clone") return;
      setImmediate(() => {
        if (!response.headersSent && !response.destroyed) writeFileSync(admissionFile, "");
      });
    });
  });
}

export const { inspectAgentModels } = runtime;

export function createAcpRuntime(options) {
  const instance = runtime.createAcpRuntime(options);
  if (!admissionFile) return instance;

  const startTurn = instance.startTurn.bind(instance);
  const ensureSession = instance.ensureSession.bind(instance);
  let heldTurnStarted = false;
  let heldTurnSettled = false;
  instance.startTurn = input => {
    const turn = startTurn(input);
    if (input.text === "Hold original async") {
      heldTurnStarted = true;
      const markSettled = () => { heldTurnSettled = true; };
      turn.result.then(markSettled, markSettled);
    }
    return turn;
  };
  instance.ensureSession = input => {
    if (heldTurnStarted) {
      appendFileSync(`${admissionFile}.preparation`, heldTurnSettled ? "after\n" : "before\n");
    }
    return ensureSession(input);
  };
  return instance;
}

export function createAgentRegistry({ overrides } = {}) {
  return runtime.createAgentRegistry({
    overrides: { claude: [process.execPath, fakeAgent], ...overrides }
  });
}
