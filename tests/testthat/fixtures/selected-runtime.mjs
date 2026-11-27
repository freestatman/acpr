export function createAcpRuntime() {
  throw new Error("This fixture only supports model discovery");
}

export function createAgentRegistry() {
  return { resolve: () => ["unused-agent"] };
}

export function inspectAgentModels() {
  return { availableModelIds: ["selected-runtime-model"] };
}
