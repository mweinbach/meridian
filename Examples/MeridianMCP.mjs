// A serial tool stream per worker. Concurrent agents each own one process.
import { spawn } from "node:child_process";
import { once } from "node:events";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import assert from "node:assert/strict";

const executable = process.env.MERIDIAN_CLI || fileURLToPath(new URL("../.build/release/meridian", import.meta.url));

export async function withMeridian({workspace, project, worker}, run) {
  const args = ["mcp", "--workspace", workspace];
  if (project) args.push("--project", project);
  const child = spawn(executable, args, {stdio: ["pipe", "pipe", "inherit"]});
  const closed = once(child, "close");
  const replies = createInterface({input: child.stdout})[Symbol.asyncIterator]();
  let id = 0;
  async function request(method, params) {
    const line = JSON.stringify({jsonrpc: "2.0", id: ++id, method, params});
    child.stdin.write(line + "\n");
    const {value} = await replies.next();
    assert.ok(value, worker + " exited before replying");
    const reply = JSON.parse(value);
    assert.equal(reply.id, id);
    assert.ok(!reply.error, JSON.stringify(reply.error));
    return reply.result;
  }
  async function call(name, args = {}) {
    const reply = await request("tools/call", {name, arguments: args});
    const parsed = JSON.parse(reply.content[0].text);
    assert.ok(!reply.isError && parsed.ok, worker + " / " + name + " " + JSON.stringify(parsed.error));
    return parsed.result;
  }
  try {
    await request("initialize", {protocolVersion: "2025-11-25", capabilities: {}, clientInfo: {name: worker, version: "1"}});
    child.stdin.write(JSON.stringify({jsonrpc: "2.0", method: "notifications/initialized"}) + "\n");
    return await run(call);
  } finally {
    child.stdin.end();
    const [code] = await closed;
    assert.equal(code, 0, worker + " failed");
  }
}
