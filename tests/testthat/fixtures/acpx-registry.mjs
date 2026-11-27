import { channel } from "node:diagnostics_channel";
import { writeFileSync } from "node:fs";
import { fileURLToPath, pathToFileURL } from "node:url";

const runtime = await import(pathToFileURL(process.env.ACPR_TEST_ACPX_RUNTIME).href);
const fakeAgent = fileURLToPath(new URL("fake-agent.mjs", import.meta.url));

const admissionFile = process.env.ACPR_TEST_CLONE_ADMISSION_FILE;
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

export const { createAcpRuntime, inspectAgentModels } = runtime;

export function createAgentRegistry({ overrides } = {}) {
  return runtime.createAgentRegistry({
    overrides: { claude: [process.execPath, fakeAgent], ...overrides }
  });
}
