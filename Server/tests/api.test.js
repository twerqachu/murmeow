// Needs a Postgres of its own: TEST_DATABASE_URL=postgres://localhost/murmeow_test npm test
import assert from "node:assert/strict";
import crypto from "node:crypto";
import http from "node:http";
import { after, before, test } from "node:test";
import zlib from "node:zlib";

const KEY = "a-key-that-is-long-enough-for-this";
process.env.MURMEOW_KEY = KEY;
if (!process.env.TEST_DATABASE_URL) throw new Error("TEST_DATABASE_URL is not set");
process.env.DATABASE_URL = process.env.TEST_DATABASE_URL;
delete process.env.DATABASE_URL_POOLED;
const { default: api, PART } = await import("../lib/api.js");
const { close, db } = await import("../lib/db.js");

let base, server;
before(async () => {
  const { default: pg } = await import("pg");
  const c = new pg.Client(process.env.DATABASE_URL);
  await c.connect();
  await c.query("DROP SCHEMA IF EXISTS murmeow CASCADE");
  await c.end();
  server = http.createServer(api).listen(0);
  await new Promise((ok) => server.once("listening", ok));
  base = `http://localhost:${server.address().port}/api/`;
});
after(async () => { server.closeAllConnections(); server.close(); await close(); });

const call = (method, path, body, headers = {}) => fetch(base + path, {
  method, headers: { Authorization: `Bearer ${KEY}`, ...headers }, body: body == null || Buffer.isBuffer(body) ? body : JSON.stringify(body),
});
const b64 = (v) => Buffer.from(JSON.stringify(v)).toString("base64");
const record = (id, title, more = {}) => ({
  version: 1, modified: 800000000.123456,
  record: { id: id.toUpperCase(), title, hasCustomTitle: false, createdAt: 799999999.98765, duration: 61.5, source: "recorded", isFavorite: false, markers: [], waveform: [0.1, 0.33333],
    requestedLanguage: "ru", transcript: b64({ segments: [{ start: 0, end: 2, text: " Привет, Ёжик\0" }] }), analysis: b64({ tldr: "О еже", summary: [], tags: [], actionItems: ["Купить Молоко"] }), ...more },
});
const put = (id, e, seen) => call("PUT", `record?id=${id}`, e, { "X-Seen": String(seen) });
const look = async () => (await call("GET", "look")).json();

test("nothing without the key", async () => {
  for (const p of ["look", "recordings", "shelves", "revision", `file?id=${crypto.randomUUID()}&kind=audio`]) assert.equal((await fetch(base + p)).status, 401, p);
  assert.equal((await fetch(base + "look", { headers: { Authorization: "Bearer wrong" } })).status, 401);
  assert.equal((await fetch(base + "login", { method: "POST", body: JSON.stringify({ key: "wrong" }) })).status, 401);
  assert.equal((await fetch(base + "look", { headers: { Cookie: `murmeow=${Date.now() + 1e9}.${"0".repeat(64)}` } })).status, 401);
});

test("a recording comes back to the letter, and only over the version that was seen", async () => {
  const id = crypto.randomUUID(), e = record(id, "one");
  const { version } = await (await put(id, e, 0)).json();
  assert.deepEqual(await (await call("GET", `record?id=${id}`)).json(), e);
  assert.equal((await put(id, e, 0)).status, 409);
  assert.equal((await put(id, record(id, "two"), version)).status, 200);
  assert.equal((await put(id, record(id, "three"), version)).status, 409);
  assert.equal((await put(crypto.randomUUID(), e, 0)).status, 400);
  assert.equal((await call("DELETE", `record?id=${id}`, null, { "X-Seen": String(version) })).status, 409);
});

test("packed bodies are unpacked", async () => {
  const id = crypto.randomUUID(), r = await call("PUT", `record?id=${id}`, zlib.deflateRawSync(JSON.stringify(record(id, "packed"))), { "X-Seen": "0", "X-Packed": "deflate" });
  assert.equal(r.status, 200);
});

test("deleting leaves a mark, and coming back takes it away", async () => {
  const id = crypto.randomUUID();
  const { version } = await (await put(id, record(id, "x"), 0)).json();
  assert.equal((await call("DELETE", `record?id=${id}`, null, { "X-Seen": String(version) })).status, 200);
  let l = await look();
  assert.ok(l.deleted.some((d) => d.id === id) && !l.recordings.some((r) => r.id === id));
  await put(id, record(id, "x"), 0);
  l = await look();
  assert.ok(!l.deleted.some((d) => d.id === id) && l.recordings.some((r) => r.id === id));
});

async function upload(id, data, kind = "audio", skip = []) {
  const hash = crypto.createHash("sha256").update(data).digest("hex");
  for (let n = 0; n * PART < data.length; n++) if (!skip.includes(n)) await call("PUT", `part?hash=${hash}&n=${n}`, data.subarray(n * PART, (n + 1) * PART));
  return [hash, await call("POST", `file?id=${id}`, { kind, hash, size: data.length })];
}

test("files go in parts and come out in ranges", async () => {
  const id = crypto.randomUUID(), data = crypto.randomBytes(PART * 2 + 12345);
  const { version } = await (await put(id, record(id, "sound"), 0)).json();
  const [hash, half] = await upload(id, data, "audio", [1]);
  assert.equal(half.status, 409);
  assert.deepEqual(await (await call("GET", `parts?hash=${hash}`)).json(), [0, 2]);
  assert.equal((await upload(id, data, "audio", [0, 2]))[1].status, 200);
  const whole = Buffer.from(await (await call("GET", `file?id=${id}&kind=audio`)).arrayBuffer());
  assert.ok(whole.equals(data));
  for (const [range, from, to] of [["bytes=0-1", 0, 2], [`bytes=${PART - 5}-${PART + 5}`, PART - 5, PART + 6], ["bytes=-10", data.length - 10, data.length], ["bytes=100-", 100, 100 + PART]]) {
    const r = await call("GET", `file?id=${id}&kind=audio`, null, { Range: range });
    assert.equal(r.status, 206);
    assert.equal(r.headers.get("content-range"), `bytes ${from}-${to - 1}/${data.length}`);
    assert.ok(Buffer.from(await r.arrayBuffer()).equals(data.subarray(from, to)), range);
  }
  assert.equal((await call("GET", `file?id=${id}&kind=audio`, null, { Range: `bytes=${data.length}-` })).status, 416);
  await call("DELETE", `record?id=${id}`, null, { "X-Seen": String(version) });
  assert.equal((await (await db()).query("SELECT 1 FROM murmeow.file_parts WHERE hash = $1", [hash])).rowCount, 0);
});

test("a file that is not what it says is refused", async () => {
  const id = crypto.randomUUID(), hash = crypto.createHash("sha256").update("a").digest("hex");
  await call("PUT", `part?hash=${hash}&n=0`, Buffer.from("b"));
  assert.equal((await call("POST", `file?id=${id}`, { kind: "audio", hash, size: 1 })).status, 409);
  assert.deepEqual(await (await call("GET", `parts?hash=${hash}`)).json(), []);
});

test("the page signs in, searches, changes and deletes", async () => {
  const r = await fetch(base + "login", { method: "POST", body: JSON.stringify({ key: KEY }) });
  const set = r.headers.get("set-cookie");
  assert.match(set, /HttpOnly; SameSite=Strict/);
  const Cookie = set.split(";")[0], page = (m, p, b, h = { "X-Murmeow": "1" }) => fetch(base + p, { method: m, headers: { Cookie, ...h }, body: b && JSON.stringify(b) });
  const id = crypto.randomUUID();
  await put(id, record(id, "Прогулка 100%"), 0);
  const find = async (q) => (await (await page("GET", `recordings?q=${encodeURIComponent(q)}`)).json()).recordings.some((x) => x.id === id);
  assert.ok(await find("ЕЖИК прогулка"));
  assert.ok(await find("100%"));
  assert.ok(!(await find("ежик самолёт")));
  assert.equal((await page("PATCH", `recording?id=${id}`, { title: "no" }, {})).status, 403);
  const changed = await (await page("PATCH", `recording?id=${id}`, { title: "Лес", favorite: true, done: { kind: "action", text: "Купить Молоко", value: true } })).json();
  assert.equal(changed.title, "Лес");
  assert.deepEqual(changed.states, { "action:купить молоко": { done: true } });
  const e = await (await call("GET", `record?id=${id}`)).json();
  assert.ok(e.record.hasCustomTitle && e.record.isFavorite && e.record.createdAt === 799999999.98765 && Math.abs(e.modified + 978307200 - Date.now() / 1000) < 5);
  assert.equal((await page("DELETE", `recording?id=${id}`)).status, 200);
  assert.equal((await page("GET", `recording?id=${id}`)).status, 404);
});

test("papers keep their versions", async () => {
  const q = "paper?shelf=Notebooks&key=K", paper = { version: 1, modified: 5, value: b64({ id: "K", name: "Trip", entries: [] }) };
  const { version } = await (await call("PUT", q, paper, { "X-Seen": "0" })).json();
  assert.equal((await call("PUT", q, paper, { "X-Seen": "0" })).status, 409);
  assert.deepEqual(await (await call("GET", "papers?shelf=Notebooks")).json(), [{ key: "K", version, paper }]);
  assert.equal((await (await call("GET", "shelves")).json()).notebooks[0].name, "Trip");
});
