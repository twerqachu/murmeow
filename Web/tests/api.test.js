// Runs only against a throwaway database: TEST_DATABASE_URL=postgres://localhost:5599/test npm test
import assert from "node:assert/strict";
import crypto from "node:crypto";
import fs from "node:fs";
import http from "node:http";
import { after, before, beforeEach, test } from "node:test";
import pg from "pg";

const url = process.env.TEST_DATABASE_URL;
if (!url || !["localhost", "127.0.0.1"].includes(new URL(url).hostname)) throw new Error("TEST_DATABASE_URL has to be a database on this computer: the tests empty it");
process.env.DATABASE_URL = url;
process.env.DATABASE_URL_POOLED = "";
const KEY = (process.env.MURMEOW_KEY = "k".repeat(24));
const { close } = await import("../api/_base.js");
const api = {};
for (const n of ["auth", "doc", "img", "locks", "recordings", "shelves"]) api[n] = (await import(`../api/${n}.js`)).default;

let c, server, base, cookie;
const sql = async (q, ...p) => (await c.query(q, p)).rows;
async function call(path, { method = "GET", body, as = cookie, headers = {} } = {}) {
  const r = await fetch(`${base}/api/${path}`, { method, headers: { ...(as && { Cookie: as }), "X-Murmeow": "1", ...headers }, body: body && JSON.stringify(body) });
  const text = await r.text();
  return { status: r.status, headers: r.headers, text, ...(text.startsWith("{") ? JSON.parse(text) : {}) };
}
const doc = (id) => `doc?id=${encodeURIComponent(id)}`;
const make = (id, content, mode = "private_plain", token = null) => sql("INSERT INTO documents (id, content, share_mode, is_public, share_token, embedding) VALUES ($1, $2, $3, $4, $5, 'v')", id, content, mode, mode === "public", token);
const print = (s) => crypto.createHash("md5").update(s).digest("hex");
const pack = (v) => JSON.stringify({ version: 1, modified: 1, value: Buffer.from(JSON.stringify(v)).toString("base64") });
const paper = async (key) => JSON.parse(Buffer.from(JSON.parse((await sql("SELECT paper FROM murmeow.papers WHERE key = $1", key))[0].paper).value, "base64"));

before(async () => {
  c = new pg.Client({ connectionString: url });
  await c.connect();
  await c.query("DROP SCHEMA IF EXISTS murmeow CASCADE; DROP SCHEMA public CASCADE; CREATE SCHEMA public");
  await c.query(fs.readFileSync(new URL("../../Common/Docs/schema.sql", import.meta.url), "utf8"));
  server = http.createServer((req, res) => api[new URL(req.url, "http://x").pathname.slice(5)](req, res));
  await new Promise((r) => server.listen(0, "127.0.0.1", r));
  base = `http://localhost:${server.address().port}`.replace("localhost", "127.0.0.1");
});
beforeEach(async () => {
  await c.query("TRUNCATE documents, document_versions, images, passkeys, auth_challenges, sessions, murmeow.papers, murmeow.documents");
  cookie = null;
  cookie = (await call("auth?action=key", { method: "POST", body: { key: KEY } })).headers.get("set-cookie").split(";")[0];
});
after(async () => { server.close(); await close(); await c.end(); });

test("nothing is shown or changed without signing in", async () => {
  await make("Secret.md", "words");
  for (const p of ["doc?list=1", "doc?revision=1", "doc?q=words", "doc?links=a", doc("Secret.md"), "img?id=a", "locks", `locks?picture=${crypto.randomUUID()}`, "recordings", "recordings?q=words", `recordings?id=${crypto.randomUUID()}`, "shelves", "shelves?tags=1"]) assert.equal((await call(p, { as: null })).status, 401, p);
  for (const m of ["PUT", "PATCH", "DELETE"]) assert.equal((await call(doc("Secret.md"), { method: m, body: {}, as: null })).status, 401);
  assert.equal((await call("img", { method: "POST", body: {}, as: null })).status, 401);
  assert.equal((await call("auth?action=register-options", { method: "POST", as: null })).status, 401);
  assert.equal((await call("auth?action=key", { method: "POST", body: { key: "wrong" }, as: null })).status, 401);
  assert.equal((await call(doc("Secret.md"), { method: "DELETE", headers: { "X-Murmeow": "" } })).status, 403);
  assert.equal((await call(doc("Secret.md"), { method: "DELETE", headers: { Origin: "https://evil.example" } })).status, 403);
  assert.equal((await sql("SELECT 1 FROM documents")).length, 1);
  await call("auth?action=logout", { method: "POST" });
  assert.equal((await call("doc?list=1")).status, 401);
});

test("without MURMEOW_KEY nobody gets in by a key", async () => {
  process.env.MURMEOW_KEY = "";
  try { for (const key of ["", undefined, KEY]) assert.equal((await call("auth?action=key", { method: "POST", body: { key } })).status, 401); } finally { process.env.MURMEOW_KEY = KEY; }
});

test("a Passkey is added and lets in, once for each question", async () => {
  const { publicKey, privateKey } = crypto.generateKeyPairSync("ec", { namedCurve: "P-256" }), b64 = (b) => Buffer.from(b).toString("base64url");
  const said = (type, challenge, origin = base) => b64(JSON.stringify({ type, challenge, origin }));
  const { challenge } = await call("auth?action=register-options", { method: "POST" });
  assert.equal((await call("auth?action=register-verify", { method: "POST", body: { id: "p", clientDataJSON: said("webauthn.create", challenge), publicKeySpki: b64(publicKey.export({ type: "spki", format: "der" })), wrappedKey: "w" } })).status, 200);
  const login = async (over = {}) => {
    const o = await call("auth?action=login-options", { method: "POST", as: null }), clientDataJSON = said("webauthn.get", o.challenge, over.origin);
    const data = Buffer.concat([crypto.createHash("sha256").update(over.rp ?? "127.0.0.1").digest(), Buffer.from([1, 0, 0, 0, 5])]);
    const signature = b64(crypto.sign("sha256", Buffer.concat([data, crypto.createHash("sha256").update(Buffer.from(clientDataJSON, "base64url")).digest()]), privateKey));
    const body = { id: "p", authenticatorData: b64(data), clientDataJSON, signature: over.signature ?? signature };
    return { body, ...(await call("auth?action=login-verify", { method: "POST", as: null, body })) };
  };
  const a = await login();
  assert.equal(a.status, 200);
  assert.equal(a.wrappedKey, "w");
  assert.equal((await call("doc?list=1", { as: a.headers.get("set-cookie").split(";")[0] })).status, 200);
  assert.equal((await call("auth?action=login-verify", { method: "POST", as: null, body: a.body })).status, 400);
  assert.equal((await login({ origin: "https://evil.example" })).status, 400);
  assert.equal((await login({ rp: "evil.example" })).status, 401);
  assert.equal((await login({ signature: b64("no") })).status, 401);
});

test("a note is made, saved and kept among the versions", async () => {
  const a = await call(doc("Work/Plan.md"), { method: "PUT", body: { content: "one" } });
  assert.equal(a.print, print("one"));
  assert.deepEqual(await sql("SELECT share_mode, is_public FROM documents"), [{ share_mode: "private_plain", is_public: false }]);
  const again = await call(doc("Work/Plan.md"), { method: "PUT", body: { content: "other" } });
  assert.equal(again.status, 409); assert.equal(again.taken, true);
  await sql("UPDATE documents SET embedding = 'v'");
  const b = await call(doc("Work/Plan.md"), { method: "PUT", body: { content: "two", print: a.print } });
  await call(doc("Work/Plan.md"), { method: "PUT", body: { content: "three", print: b.print } });
  assert.deepEqual(await sql("SELECT content, embedding FROM documents"), [{ content: "three", embedding: null }]);
  assert.deepEqual(await sql("SELECT content FROM document_versions"), [{ content: "one" }]);
  await call(doc("Work/Plan.md"), { method: "DELETE" });
  assert.deepEqual((await sql("SELECT content FROM document_versions ORDER BY id")).map((v) => v.content), ["one", "three"]);
  for (const id of ["../a.md", "a//b.md", "a/ b.md", "x".repeat(129)]) assert.equal((await call(doc(id), { method: "PUT", body: { content: "" } })).status, 400, id);
});

test("what was changed elsewhere is not written over", async () => {
  await make("a.md", "theirs");
  const r = await call(doc("a.md"), { method: "PUT", body: { content: "mine", print: print("older") } });
  assert.equal(r.status, 409); assert.equal(r.changed, true);
  assert.equal((await sql("SELECT content FROM documents"))[0].content, "theirs");
});

test("an encrypted note stays encrypted, and a plain one plain", async () => {
  await make("voice/a", "pumice:enc:v1:a:b", "private");
  await make("b.md", "open");
  assert.equal((await call(doc("voice/a"), { method: "PUT", body: { content: "open", print: print("pumice:enc:v1:a:b") } })).status, 409);
  assert.equal((await call(doc("b.md"), { method: "PUT", body: { content: "pumice:enc:v1:a:b", print: print("open") } })).status, 409);
  assert.equal((await call(doc("voice/a"), { method: "PUT", body: { content: "pumice:enc:v1:c:d", print: print("pumice:enc:v1:a:b") } })).status, 200);
  assert.equal((await sql("SELECT share_mode FROM documents WHERE id = 'voice/a'"))[0].share_mode, "private");
  assert.deepEqual((await call("doc?q=enc")).ids, []);
});

test("the app's note is renamed with the document, and links follow", async () => {
  const id = "0A0B0C0D-0000-4000-8000-000000000001";
  await make("Plan.md", "body"); await make("Other.md", "see [[plan]] and [[Plan#a|that]], not [[Planet]]"); await make("Taken.md", "");
  await sql("INSERT INTO murmeow.papers VALUES ('Notes', $1, 1, $2)", id, pack({ id, created: 5, modified: 6, pinned: true, folder: "", text: { title: "Plan", body: "body" }, steps: ["00"], extra: { kept: 1 } }));
  await sql("INSERT INTO murmeow.documents VALUES ($1, 'Plan.md', $2)", id, print("body"));
  assert.equal((await call(doc("Plan.md"), { method: "PATCH", body: { id: "Taken.md" } })).taken, true);
  const r = await call(doc("Plan.md"), { method: "PATCH", body: { id: "Work/Big plan.md" } });
  assert.equal(r.status, 200);
  const p = await paper(id);
  assert.equal(p.text.title, "Big plan"); assert.equal(p.text.body, "body"); assert.equal(p.folder, "Work"); assert.equal(p.pinned, true); assert.equal(p.created, 5); assert.deepEqual(p.extra, { kept: 1 });
  assert.deepEqual(p.steps, ["00", crypto.createHash("sha256").update("Plan\nbody").digest("hex").slice(0, 16)]);
  assert.ok(p.modified > 6);
  assert.deepEqual(await sql("SELECT doc, print FROM murmeow.documents"), [{ doc: "Work/Big plan.md", print: print("body") }]);
  assert.equal((await sql("SELECT content FROM documents WHERE id = 'Other.md'"))[0].content, "see [[Big plan]] and [[Big plan#a|that]], not [[Planet]]");
  assert.deepEqual((await call(`doc?links=${encodeURIComponent("Work/Big plan.md")}`)).ids, ["Other.md"]);
  const l = await call("doc?list=1");
  assert.deepEqual(l.docs.filter((d) => d.pinned).map((d) => d.id), ["Work/Big plan.md"]);
});

test("a locked note of the app is left as it is", async () => {
  const id = "0A0B0C0D-0000-4000-8000-000000000002", locked = pack({ id, sealed: "AAAA" });
  await make("a.md", "x");
  await sql("INSERT INTO murmeow.papers VALUES ('Notes', $1, 1, $2)", id, locked);
  await sql("INSERT INTO murmeow.documents VALUES ($1, 'a.md', 'p')", id);
  assert.equal((await call(doc("a.md"), { method: "PATCH", body: { id: "b.md" } })).status, 200);
  assert.equal((await sql("SELECT paper FROM murmeow.papers"))[0].paper, locked);
  assert.equal((await call("doc?list=1")).locked, 1);
});

test("a link opens its own note and its pictures, and nothing else", async () => {
  await make("open.md", "![](/api/img?id=a.png)", "public", "token"); await make("closed.md", "x", "private_plain", "token"); await make("half.md", "pumice:enc:link:v1:x", "link", "t2");
  await sql("INSERT INTO images (id, mime, data) VALUES ('a.png', 'image/png', 'x'), ('b.png', 'image/png', 'x'), ('c', 'text/html', '<b>')");
  assert.equal((await call(`${doc("open.md")}&h=token`, { as: null })).status, 200);
  assert.equal((await call(`${doc("half.md")}&h=t2`, { as: null })).status, 200);
  for (const p of [`${doc("open.md")}&h=no`, `${doc("open.md")}&h=`, `${doc("closed.md")}&h=token`]) assert.notEqual((await call(p, { as: null })).status, 200, p);
  assert.equal((await call("img?id=a.png&doc=open.md&h=token", { as: null })).status, 200);
  assert.equal((await call("img?id=b.png&doc=open.md&h=token", { as: null })).status, 401);
  assert.equal((await call("img?id=c")).headers.get("content-type"), "application/octet-stream");
  assert.equal((await call(doc("open.md"), { method: "PATCH", body: { id: "new.md" } })).open, true);
});

test("pictures, words, tags and shelves", async () => {
  const p = await call("img", { method: "POST", body: { mime: "image/jpeg", data: Buffer.from("jpeg").toString("base64"), doc: "a.md" } });
  assert.equal((await call(p.url.slice(5))).text, "jpeg");
  assert.equal((await call("img", { method: "POST", body: { mime: "image/svg+xml", data: "AAAA" } })).status, 400);
  await make("a.md", "Buy 100% milk #Home\n```\n#no\n```"); await make("Архив.md", "Ёлка [[A]]"); await make("b.md", "---\ntags: [work, home]\n---\nmilk");
  assert.deepEqual((await call(`doc?q=${encodeURIComponent("100% MILK")}`)).ids, ["a.md"]);
  assert.deepEqual((await call(`doc?q=${encodeURIComponent("архив ёлка")}`)).ids, ["Архив.md"]);
  assert.deepEqual((await call("shelves?tags=1")).tags.map((x) => [x.name, x.docs.length]), [["home", 2], ["work", 1]]);
  const note = "0a0b0c0d-0000-4000-8000-000000000003";
  await sql("INSERT INTO murmeow.documents VALUES ($1, 'a.md', 'p')", note);
  await sql("INSERT INTO murmeow.papers VALUES ('Notebooks', 'n', 1, $1), ('Reminders', 'r', 1, $2)", pack({ id: "N", name: "Home", isLife: false, notes: [{ note: note.toUpperCase() }], entries: [] }), pack([{ text: "call", at: 0, status: "on" }, { text: "?", at: 0, status: "asked" }]));
  const s = await call("shelves");
  assert.deepEqual(s.notebooks[0].notes, ["a.md"]);
  assert.deepEqual(s.reminders, [{ who: "", text: "call", at: "2001-01-01T00:00:00.000Z", done: false }]);
});

const N = (n) => `0A0B0C0D-0000-4000-8000-00000000000${n}`;
async function noted(n, id, more = {}) {
  const dir = id.split("/").slice(0, -1).join("/");
  await make(id, "x");
  await sql("INSERT INTO murmeow.papers VALUES ('Notes', $1, 1, $2)", N(n), pack({ id: N(n), created: 5, modified: 6, pinned: false, folder: dir, text: { title: id.split("/").pop().slice(0, -3), body: "x" }, ...more }));
  await sql("INSERT INTO murmeow.documents VALUES ($1, $2, 'p')", N(n), id);
}
const books = async () => Object.fromEntries((await call("shelves")).notebooks.map((n) => [n.full, n.notes]));

test("the folders of Pumice are notebooks", async () => {
  // Common/Tests/NoteTests.swift has the same two.
  const { idOf } = await import("../api/_papers.js");
  assert.equal(idOf("work").toLowerCase(), "c3a68c8d-3a4b-8483-0033-cb22166299a2");
  assert.equal(idOf("Работа/Йога".normalize("NFD")).toLowerCase(), "2c4143eb-ca89-b133-ce02-67e35ba6249e");
  await make("Work/Plans/a.md", "x"); await make("root.md", "x"); await make("Safe/s.md", "pumice:enc:v1:a:b", "private");
  await noted(1, "Home/new.md"); await noted(2, "Home/out.md", { shelved: "Home" }); await noted(3, "Work/moved.md", { shelved: "Home" });
  await sql("INSERT INTO murmeow.papers VALUES ('Notebooks', 'H', 1, $1)", pack({ id: "H", name: "Home", created: 0, entries: [], notes: [{ note: N(3), added: 1 }] }));
  assert.deepEqual(await books(), { Home: ["Home/new.md"], Work: ["Work/moved.md"], "Work / Plans": ["Work/Plans/a.md"] });
  assert.equal((await sql("SELECT 1 FROM murmeow.papers WHERE shelf = 'Notebooks'")).length, 1, "looking changes nothing");
});

test("a notebook lies in another one", async () => {
  await sql("DELETE FROM murmeow.papers"); await sql("DELETE FROM murmeow.documents"); await sql("DELETE FROM documents");
  const add = (id, more) => sql("INSERT INTO murmeow.papers VALUES ('Notebooks', $1, 1, $2)", id, pack({ id, created: 0, entries: [], notes: [], ...more }));
  await add("A", { name: "Дом", parent: "A" }); await add("B", { name: "Сад", parent: "a" }); await add("C", { name: "Дом / Кухня" }); await add("D", { name: "Раз", parent: "E" }); await add("E", { name: "Два", parent: "D" }); await add("F", { name: "Ничей", parent: "Z" });
  const all = (await call("shelves")).notebooks, seen = (x) => Object.fromEntries(x.map((n) => [n.full, n.parent]));
  assert.deepEqual(seen(all), { Дом: null, "Дом / Сад": "A", "Дом / Кухня": "A", Раз: null, Два: null, Ничей: null });
  const post = (name, inside) => call("shelves", { method: "POST", body: { name, inside } }), { id } = await post("Грядки", "B");
  assert.equal((await post("грядки", "B")).id, id, "there is one already"); assert.equal((await post("X", "nowhere")).status, 404);
  const made = (await call("shelves")).notebooks.find((n) => n.id === id);
  assert.equal(made.path, "Дом/Сад/Грядки"); assert.equal(made.parent, "B");
  assert.equal((await post("Дом / Сад / Грядки")).id, id, "found by its path");
});

test("a note is put into a notebook and taken out as the app does it", async () => {
  await noted(1, "Home/a.md");
  const { id } = await call("shelves", { method: "POST", body: { name: "Дача / Сад" } });
  assert.equal((await call("shelves", { method: "POST", body: { name: "дача/сад" } })).id, id, "there is one already");
  assert.equal((await call("shelves", { method: "POST", body: { name: " / " } })).status, 400);
  const put = (doc, notebook, inside) => call("shelves", { method: "POST", body: { doc, notebook, inside } });
  const before = (await sql("SELECT last_value FROM murmeow.version"))[0].last_value;
  assert.equal((await put("Home/a.md", id, true)).status, 200);
  assert.deepEqual(await books(), { "Дача / Сад": ["Home/a.md"], Home: ["Home/a.md"] });
  assert.equal((await paper(N(1))).shelved, "Home"); assert.equal((await paper(N(1))).modified, 6, "the words are as they were");
  assert.ok((await sql("SELECT min(version) AS v FROM murmeow.papers"))[0].v > before, "the apps hear of it");
  const home = (await call("shelves")).notebooks.find((n) => n.name === "Home");
  assert.equal((await put("Home/a.md", home.id.toLowerCase(), false)).status, 200);
  assert.deepEqual(await books(), { "Дача / Сад": ["Home/a.md"], Home: [] }, "it stays out");
  await sql("UPDATE murmeow.papers SET paper = $1 WHERE key = $2", pack({ ...(await paper(id)), cover: { seed: 3, drawn: ["#"] }, entries: [{ recording: "r", added: 1 }], extra: 1 }), id);
  await put("Home/a.md", id, false);
  const p = await paper(id);
  assert.deepEqual(p.notes, []); assert.equal(p.extra, 1); assert.deepEqual(p.cover, { seed: 3, drawn: ["#"] }); assert.equal(p.entries.length, 1);
  await make("Work/c.md", "x");
  assert.equal((await put("Home/a.md", (await call("shelves")).notebooks.find((n) => n.name === "Work").id, true)).status, 200, "a notebook no app has made yet");
  assert.deepEqual((await books()).Work, ["Home/a.md", "Work/c.md"]);
  await make("fresh.md", "x");
  assert.equal((await put("fresh.md", id, true)).unseen, true);
  assert.equal((await put("Home/a.md", "none", true)).status, 404);
  await sql("INSERT INTO murmeow.papers VALUES ('Notes', $1, 1, $2)", N(2), pack({ id: N(2), sealed: "AAAA" })); await make("l.md", "x"); await sql("INSERT INTO murmeow.documents VALUES ($1, 'l.md', 'p')", N(2));
  assert.equal((await put("l.md", id, true)).status, 409);
  assert.equal((await call("shelves", { method: "POST", body: { name: "X" }, as: null })).status, 401);
  assert.equal((await call("shelves", { method: "POST", body: { name: "X" }, headers: { "X-Murmeow": "" } })).status, 403);
});

test("a database where only Pumice has been", async () => {
  await close();
  await c.query("ALTER SCHEMA murmeow RENAME TO away");
  try {
    await make("a.md", "x");
    assert.equal((await call("doc?list=1")).docs.length, 1);
    assert.equal((await call(doc("a.md"), { method: "PATCH", body: { id: "b.md" } })).status, 200);
    await make("Work/c.md", "x");
    assert.deepEqual(await books(), { Work: ["Work/c.md"] });
    assert.equal((await call("shelves", { method: "POST", body: { name: "X" } })).status, 409);
  } finally { await c.query("ALTER SCHEMA away RENAME TO murmeow"); }
  assert.equal((await call("shelves")).status, 200);
});

test("locked notes leave the server sealed, and their keys come to it sealed", async () => {
  const V = N(7), k = "A".repeat(80), put = (shelf, key, v) => sql("INSERT INTO murmeow.papers VALUES ($1, $2, 1, $3)", shelf, key, pack(v));
  assert.deepEqual((await call("locks")).notes, []);
  await put("Note locks", V, { id: V, wrapped: "d3Jh" });
  await put("Notes", N(1), { id: N(1), sealed: "c2Vh", vault: V, modified: 0, pinned: true });
  await put("Notes", N(2), { id: N(2), text: { title: "open", body: "words" } });
  const a = await call("locks");
  assert.deepEqual(a.notes, [{ id: N(1), of: N(1), vault: V, sealed: "c2Vh", pinned: true, at: "2001-01-01T00:00:00.000Z" }]);
  assert.deepEqual(a.vaults, [{ id: V, wrapped: "d3Jh", replaces: [], link: null }]);
  const post = (body, more) => call("locks", { method: "POST", body, ...more });
  assert.equal((await post({ id: V, key: k, master: k })).status, 200);
  assert.deepEqual((await call("locks")).vaults[0].link, { key: k, master: k });
  assert.equal((await post({ id: N(8), key: k, master: k })).status, 404);
  assert.equal((await post({ id: V, key: "plain", master: k })).status, 400);
  assert.equal((await post({ id: V, key: k, master: k }, { as: null })).status, 401);
  assert.equal((await post({ id: V, key: k, master: k }, { headers: { "X-Murmeow": "" } })).status, 403);
  assert.equal((await call(`locks?picture=${crypto.randomUUID()}`)).status, 404);
  assert.equal((await call("locks?picture=x")).status, 400);
});

test("a key that a Passkey holds is never replaced", async () => {
  const give = (id, first, more) => call("auth?action=vault-key", { method: "POST", body: { id, first, wrappedKey: "w-" + id }, ...more }), held = async () => Object.fromEntries((await sql("SELECT id, wrapped_key FROM passkeys")).map((r) => [r.id, r.wrapped_key]));
  await sql("INSERT INTO passkeys (id, public_key_spki) VALUES ('a', 'x'), ('b', 'x')");
  assert.equal((await give("a", true, { as: null })).status, 401);
  assert.equal((await give("a", true)).status, 200);
  assert.equal((await give("a", false)).status, 409);
  assert.equal((await give("b", true)).status, 409, "a second first key would split the notes");
  assert.deepEqual(await held(), { a: "w-a", b: null });
  assert.equal((await give("b", false)).status, 200);
  assert.equal((await give("none", false)).status, 409);
});

test("the server never changes the tables", () => {
  for (const f of fs.readdirSync(new URL("../api/", import.meta.url))) assert.doesNotMatch(fs.readFileSync(new URL(`../api/${f}`, import.meta.url), "utf8"), /\b(CREATE|ALTER|DROP|TRUNCATE)\s+(TABLE|SCHEMA|INDEX|EXTENSION|SEQUENCE)\b/i, f);
});

test("the words of recordings are read, searched and never written", async () => {
  const one = crypto.randomUUID().toUpperCase(), two = crypto.randomUUID().toUpperCase();
  const put = (id, more) => sql("INSERT INTO murmeow.papers (shelf, key, version, paper) VALUES ('Recording texts', $1, nextval('murmeow.version'), $2)", id, pack({ id, title: "Смета", created: 700000000, duration: 229, source: "recorded", isFavorite: false, short: "Коротко", summary: ["Раз"], tasks: [{ text: "Купить", done: true }], promises: [{ mine: true, person: "Аня", text: "Позвонить", due: 700086400, done: false }], moments: [{ time: 2, text: "Момент" }], tags: ["дом"], said: [{ start: 0, who: "Аня", text: "Привет, это 100% правда" }], ...more }));
  assert.deepEqual((await call("recordings")).recordings, []);
  await put(one);
  await put(two, { title: "Ответ", created: 700000100, answers: one, squares: ["0123"] });
  const list = await call("recordings");
  assert.deepEqual(list.recordings.map((r) => [r.title, r.duration, r.answers, r.squares]), [["Ответ", 229, one, ["0123"]], ["Смета", 229, null, null]]);
  assert.equal(list.recordings[1].at, new Date((700000000 + 978307200) * 1000).toISOString());
  assert.ok(!list.text.includes("Привет"));
  assert.equal((await call(`recordings?since=${encodeURIComponent(list.version)}`)).recordings, undefined);
  const r = await call(`recordings?id=${one.toLowerCase()}`);
  assert.deepEqual([r.said[0].text, r.tasks[0].done, r.promises[0].due], ["Привет, это 100% правда", true, new Date((700086400 + 978307200) * 1000).toISOString()]);
  assert.deepEqual((await call(`recordings?q=${encodeURIComponent("привет смета")}`)).ids, [one]);
  assert.deepEqual((await call(`recordings?q=${encodeURIComponent("100%")}`)).ids.length, 2);
  assert.deepEqual((await call("recordings?q=recorded")).ids, []);
  assert.equal((await call("recordings?id=x")).status, 400);
  assert.equal((await call(`recordings?id=${crypto.randomUUID()}`)).status, 404);
  for (const method of ["POST", "PUT", "DELETE"]) assert.equal((await call(`recordings?id=${one}`, { method, body: {} })).status, 405);
  // Switched off in the app: the browser hears of it.
  await sql("DELETE FROM murmeow.papers WHERE key = $1", two);
  assert.equal((await call(`recordings?since=${encodeURIComponent(list.version)}`)).recordings.length, 1);
});
