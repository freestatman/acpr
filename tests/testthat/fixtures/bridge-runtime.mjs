import { ServerResponse } from "node:http";
import { appendFileSync, writeFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

const runtime = await import(pathToFileURL(process.env.ACPR_TEST_REAL_RUNTIME).href);
export const { createAgentRegistry, inspectAgentModels } = runtime;

const gate = process.env.ACPR_TEST_RESPONSE_GATE;
const responseLog = process.env.ACPR_TEST_RESPONSE_LOG;
if (gate || responseLog) {
  const end = ServerResponse.prototype.end;
  ServerResponse.prototype.end = function (...args) {
    if (gate && this.req.headers["x-acpr-test-hold-response"] === "1") {
      writeFileSync(gate, "");
      return this;
    }
    if (responseLog && this.req.url === "/v1/chat/completions" && this.statusCode === 200) {
      this.once("finish", () => appendFileSync(responseLog, '{"event":"finish"}\n'));
    }
    return end.apply(this, args);
  };
}

export function createAcpRuntime(options) {
  const fixture = process.env.ACPR_TEST_BUILT_IN_FIXTURE;
  if (!fixture) return runtime.createAcpRuntime(options);

  const registry = options.agentRegistry;
  return runtime.createAcpRuntime({
    ...options,
    agentRegistry: {
      ...registry,
      resolve(name) {
        if (["claude", "codex"].includes(registry.inspect(name)?.id)) {
          return [process.execPath, fixture, "--usage", "--log-prompts", process.env.ACPR_TEST_SESSION_EVENTS];
        }
        return registry.resolve(name);
      }
    }
  });
}
