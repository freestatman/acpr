import { fileURLToPath, pathToFileURL } from "node:url";

const runtime = await import(pathToFileURL(process.env.ACPR_TEST_ACPX_RUNTIME).href);
const fakeAgent = fileURLToPath(new URL("fake-agent.mjs", import.meta.url));

export const { createAcpRuntime, inspectAgentModels } = runtime;

export function createAgentRegistry({ overrides } = {}) {
  return runtime.createAgentRegistry({
    overrides: { claude: [process.execPath, fakeAgent], ...overrides }
  });
}
