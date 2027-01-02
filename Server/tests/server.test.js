import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import net from "node:net";
import { after, before, test } from "node:test";

if (!process.env.TEST_DATABASE_URL) throw new Error("TEST_DATABASE_URL is not set");
let child, port;
before(async () => {
  const free = net.createServer().listen(0);
  await new Promise((ok) => free.once("listening", ok));
  ({ port } = free.address());
  await new Promise((ok) => free.close(ok));
  const env = { ...process.env, MURMEOW_KEY: "a-key-that-is-long-enough-for-this", DATABASE_URL: process.env.TEST_DATABASE_URL, PORT: String(port) };
  delete env.DATABASE_URL_POOLED;
  child = spawn(process.execPath, [new URL("../server.js", import.meta.url).pathname], { env, stdio: ["ignore", "pipe", "inherit"] });
  await new Promise((ok, no) => { child.stdout.once("data", ok); child.once("exit", () => no(new Error("the server did not start"))); });
});
after(() => child?.kill());

/** As it is: `fetch` would put the address in order first. */
const ask = (path) => new Promise((ok, no) => {
  let out = "";
  const s = net.connect(port, "localhost", () => s.write(`GET ${path} HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n`));
  s.on("data", (d) => (out += d)).on("end", () => ok(Number(out.split(" ")[1]))).on("error", no);
});

test("an address that is none does not end the server", async () => {
  for (const path of ["//", "http://", "//:x/api/look"]) assert.equal(await ask(path), 400, path);
  assert.equal(await ask("/"), 200);
  assert.equal(await ask("/nothing"), 404);
  assert.equal(child.exitCode, null);
});
