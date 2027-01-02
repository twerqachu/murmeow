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

test("signing out ends the session itself, and only that one", async () => {
  const signIn = async () => (await fetch(base + "login", { method: "POST", body: JSON.stringify({ key: KEY }) })).headers.get("set-cookie").split(";")[0];
  const as = (Cookie, m, p) => fetch(base + p, { method: m, headers: { Cookie, "X-Murmeow": "1" } });
  const [a, b] = [await signIn(), await signIn()];
  assert.equal((await as(a, "GET", "look")).status, 200);
  const out = await as(a, "POST", "logout");
  assert.match(out.headers.get("set-cookie"), /^murmeow=; .*Max-Age=0/);
  assert.equal((await as(a, "GET", "look")).status, 401);
  assert.equal((await as(b, "GET", "look")).status, 200);
  await (await db()).query("UPDATE murmeow.sessions SET expires = now() - interval '1 second'");
  assert.equal((await as(b, "GET", "look")).status, 401);
});

test("papers keep their versions", async () => {
  const q = "paper?shelf=Notebooks&key=K", paper = { version: 1, modified: 5, value: b64({ id: "K", name: "Trip", entries: [] }) };
  const { version } = await (await call("PUT", q, paper, { "X-Seen": "0" })).json();
  assert.equal((await call("PUT", q, paper, { "X-Seen": "0" })).status, 409);
  assert.deepEqual(await (await call("GET", "papers?shelf=Notebooks")).json(), [{ key: "K", version, paper }]);
  assert.equal((await (await call("GET", "shelves")).json()).notebooks[0].name, "Trip");
});

test("a device has a token of its own, which can be taken away", async () => {
  const made = await (await call("POST", "token", { name: "iPhone", rights: "full" })).json();
  const as = (token, method, path, body, h = {}) => fetch(base + path, { method, headers: { Authorization: `Bearer ${token}`, ...h }, body: body && JSON.stringify(body) });
  assert.match(made.token, /^mt_/);
  assert.equal((await as(made.token, "GET", "look")).status, 200);
  assert.equal((await as(made.token, "POST", "token", { name: "x", rights: "full" })).status, 403);
  const reader = await (await call("POST", "token", { name: "script", rights: "read" })).json(), id = crypto.randomUUID();
  assert.equal((await as(reader.token, "GET", "recordings")).status, 200);
  assert.equal((await as(reader.token, "PUT", `record?id=${id}`, record(id, "x"), { "X-Seen": "0" })).status, 403);
  assert.equal((await as(reader.token, "DELETE", `token?id=${made.id}`)).status, 403);
  const all = await (await as(made.token, "GET", "tokens")).json();
  assert.deepEqual(all.map((t) => [t.name, t.rights, t.mine]), [["iPhone", "full", true], ["script", "read", false]]);
  assert.ok(!JSON.stringify(all).includes(made.token));
  assert.equal((await (await db()).query("SELECT 1 FROM murmeow.tokens WHERE hash = $1", [made.token])).rowCount, 0);
  await call("DELETE", `token?id=${made.id}`);
  assert.equal((await as(made.token, "GET", "look")).status, 401);
  assert.equal((await as(reader.token, "GET", "look")).status, 200);
  process.env.MURMEOW_KEY = "another-key-that-is-long-enough-too";
  assert.equal((await as(reader.token, "GET", "look")).status, 401);
  process.env.MURMEOW_KEY = KEY;
});

const share = (id, more = {}) => call("PUT", `share?id=${id}`, { data: Buffer.from("sealed").toString("base64"), ...more });
const visit = (id, body = {}) => fetch(base + `open?id=${id}`, { method: "POST", body: JSON.stringify(body) });

test("a link opens one thing to anybody, as often as was said", async () => {
  const id = crypto.randomUUID();
  assert.equal((await fetch(base + `share?id=${id}`, { method: "PUT", body: "{}" })).status, 401);
  assert.equal((await visit(id)).status, 404);
  assert.equal((await share(id, { most: 2 })).status, 200);
  assert.equal((await visit(id)).status, 200);
  assert.equal((await (await call("GET", "shares")).json()).find((s) => s.id === id).views, 1);
  const both = await Promise.all([visit(id), visit(id), visit(id)]);
  assert.equal(both.filter((r) => r.status === 200).length, 1);
  assert.equal((await visit(id)).status, 404);
  assert.equal((await (await db()).query("SELECT 1 FROM murmeow.shares WHERE id = $1", [id])).rowCount, 0);
});

test("a link ends in time, or when it is taken back", async () => {
  const id = crypto.randomUUID(), now = Date.now() / 1000;
  assert.equal((await share(id, { expires: now - 1 })).status, 400);
  await share(id, { expires: now + 3600 });
  assert.equal((await visit(id)).status, 200);
  await (await db()).query("UPDATE murmeow.shares SET expires = now() - interval '1 second' WHERE id = $1", [id]);
  assert.equal((await visit(id)).status, 404);
  assert.ok(!(await (await call("GET", "shares")).json()).some((s) => s.id === id));
  await share(id);
  await call("DELETE", `share?id=${id}`);
  assert.equal((await visit(id)).status, 404);
});

test("a password is asked for, and cannot be guessed for long", async () => {
  const id = crypto.randomUUID(), proof = "a".repeat(64);
  await share(id, { proof, most: 5 });
  assert.deepEqual(await (await visit(id)).json(), { error: "password" });
  assert.deepEqual(await (await visit(id, { proof: "b".repeat(64) })).json(), { error: "wrong" });
  assert.equal(Buffer.from((await (await visit(id, { proof })).json()).data, "base64").toString(), "sealed");
  assert.equal((await (await call("GET", "shares")).json()).find((s) => s.id === id).views, 1);
  await Promise.all(Array.from({ length: 25 }, () => visit(id, { proof: "c".repeat(64) })));
  assert.equal((await visit(id, { proof })).status, 404);
});

test("the page gets plain notes, and of locked ones only how many", async () => {
  const paper = (n) => ({ version: 1, modified: 5, value: b64(n) }), a = crypto.randomUUID().toUpperCase(), b = crypto.randomUUID().toUpperCase();
  await call("PUT", `paper?shelf=Notes&key=${a}`, paper({ id: a, modified: 5, folder: "Home", text: { title: "Plan", body: "- [ ] x" } }), { "X-Seen": "0" });
  await call("PUT", `paper?shelf=Notes&key=${b}`, paper({ id: b, modified: 5, folder: "", sealed: "AAAA" }), { "X-Seen": "0" });
  const r = await (await call("GET", "notes")).json();
  assert.equal(r.locked, 1);
  assert.deepEqual(r.notes.map((n) => [n.id, n.title]), [[a.toLowerCase(), "Plan"]]);
});

test("pictures of notes come and go", async () => {
  const id = crypto.randomUUID(), data = Buffer.from([0xff, 0xd8, 0xff, 1, 2]);
  await call("PUT", `picture?id=${id}`, data);
  assert.deepEqual(await (await call("GET", "pictures")).json(), [id]);
  const r = await call("GET", `picture?id=${id}`);
  assert.equal(r.headers.get("content-type"), "image/jpeg");
  assert.ok(Buffer.from(await r.arrayBuffer()).equals(data));
  await call("DELETE", `picture?id=${id}`);
  assert.equal((await call("GET", `picture?id=${id}`)).status, 404);
});

test("somebody who has not signed in cannot send much", async () => {
  const much = "a".repeat(200_000), bomb = zlib.deflateRawSync("a".repeat(5_000_000));
  for (const p of ["login", `open?id=${crypto.randomUUID()}`]) {
    assert.equal((await fetch(base + p, { method: "POST", body: JSON.stringify({ key: much, proof: much }) })).status, 413, p);
    // Without saying how much it will be.
    const sent = await fetch(base + p, { method: "POST", duplex: "half", body: new Blob([much]).stream() }).then((r) => r.status, () => 413);
    assert.equal(sent, 413, p);
    assert.equal((await fetch(base + p, { method: "POST", body: bomb, headers: { "X-Packed": "deflate" } })).status, bomb.length > 4096 ? 413 : 400, p);
    assert.equal((await fetch(base + p, { method: "POST", body: zlib.deflateRawSync("a".repeat(100_000)), headers: { "X-Packed": "deflate" } })).status, 400, p);
    assert.equal((await fetch(base + p, { method: "POST", body: "null" })).status, p === "login" ? 401 : 404, p);
  }
  assert.equal((await fetch(base + "login", { method: "POST", body: JSON.stringify({ key: KEY }) })).status, 200);
});

test("a notebook in another one is named in full", async () => {
  const a = crypto.randomUUID().toUpperCase(), b = crypto.randomUUID().toUpperCase();
  for (const [id, name, parent] of [[a, "Дом", a], [b, "Сад", a]]) assert.equal((await call("PUT", `paper?shelf=Notebooks&key=${id}`, { version: 1, modified: 5, value: b64({ id, name, parent, entries: [] }) }, { "X-Seen": "0" })).status, 200);
  const { notebooks } = await (await call("GET", "shelves")).json();
  assert.deepEqual([a, b].map((id) => notebooks.find((n) => n.id === id).name), ["Дом", "Дом / Сад"]);
});

test("a notebook names its notes", async () => {
  const id = crypto.randomUUID(), note = crypto.randomUUID().toUpperCase();
  const paper = { version: 1, modified: 1, value: b64({ id, name: "Trip", entries: [], notes: [{ note, added: 1 }] }) };
  assert.equal((await call("PUT", `paper?shelf=Notebooks&key=${id}`, paper, { "X-Seen": "0" })).status, 200);
  const { notebooks } = await (await call("GET", "shelves")).json();
  assert.deepEqual(notebooks.find((n) => n.id === id).notes, [note.toLowerCase()]);
});
