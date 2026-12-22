// ACP agents launch this stdio server. Only its session-scoped credential
// travels to the agent. The bridge owns the pending ellmer request.
import readline from "node:readline";

const endpoint = process.argv[2];
const token = process.env.ACPR_MCP_TOKEN;
const lines = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });

lines.on("line", async line => {
  let id = null;
  const reply = body => process.stdout.write(JSON.stringify({ jsonrpc: "2.0", id, ...body }) + "\n");
  try {
    const message = JSON.parse(line);
    if (message.id === undefined) return;
    id = message.id;
    if (message.method === "initialize") {
      return reply({ result: {
        protocolVersion: "2025-06-18",
        capabilities: { tools: {} },
        serverInfo: { name: "acpr", version: "0.1.0" }
      } });
    }
    if (message.method === "ping") return reply({ result: {} });
    if (!["tools/list", "tools/call"].includes(message.method)) {
      return reply({ error: { code: -32601, message: "Method not found" } });
    }
    const response = await fetch(endpoint, {
      method: "POST", headers: { Authorization: "Bearer " + token },
      body: JSON.stringify({ method: message.method, params: message.params }),
      redirect: "error"
    });
    if (!response.ok) throw new Error("Tool session unavailable");
    reply(await response.json());
  } catch (err) {
    reply({ error: { code: -32603, message: err.message } });
  }
});
