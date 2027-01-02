import crypto from "node:crypto";
import zlib from "node:zlib";
import { promisify } from "node:util";
import { db, tx } from "./db.js";
import { DAYS, hashSession, hashToken, isKey, newSession, newToken, same, sessionCookie, who } from "./auth.js";
import { change, columns, fold, open, toISO, unpack } from "./record.js";

/** Files are kept in parts of this size, each a request of its own: Vercel takes no more than 4.5 MB at once. */
export const PART = 3 * 1024 * 1024;
const MOST = 64 * 1024 * 1024;
/** From somebody who has not signed in: a key or a proof is all they have to say. */
const LITTLE = 4096;
const UUID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const HASH = /^[0-9a-f]{64}$/;
const MIME = { audio: "audio/mp4", picture: "image/png" };
const inflate = promisify(zlib.inflateRaw), gzip = promisify(zlib.gzip);

class Refusal extends Error { constructor(status, message) { super(message); this.status = status; } }
const refuse = (status, message) => { throw new Refusal(status, message); };

async function body(req, most = MOST) {
  // Said beforehand, it is not even read.
  if (Number(req.headers["content-length"]) > most) refuse(413, "Too large");
  const all = [];
  let size = 0;
  for await (const b of req) {
    if ((size += b.length) > most) refuse(413, "Too large");
    all.push(b);
  }
  const raw = Buffer.concat(all);
  // What `NSData.compressed(using: .zlib)` makes has no header.
  if (most === MOST && req.headers["x-packed"] === "deflate") return inflate(raw, { maxOutputLength: MOST }).catch(() => refuse(400, "Cannot be unpacked"));
  return raw;
}

async function json(req, most) {
  try { return JSON.parse((await body(req, most)).toString("utf8")); } catch (e) { if (e.status) throw e; refuse(400, "Not JSON"); }
}

async function send(req, res, value, status = 200) {
  let out = Buffer.from(typeof value === "string" ? value : JSON.stringify(value));
  res.statusCode = status;
  res.setHeader("Content-Type", "application/json; charset=utf-8");
  if (out.length > 1024 && /\bgzip\b/.test(req.headers["accept-encoding"] ?? "")) {
    out = await gzip(out);
    res.setHeader("Content-Encoding", "gzip");
  }
  res.setHeader("Content-Length", out.length);
  res.end(out);
}

const id = (q) => { const v = q.get("id"); return UUID.test(v ?? "") ? v.toLowerCase() : refuse(400, "Bad id"); };
const shelf = (q, n = "shelf") => { const v = q.get(n); return v && v.length <= 200 ? v : refuse(400, `Bad ${n}`); };

/** The version the sender has seen, 0 for "there was none". A write on top of anything else is refused, and the sender looks again. */
const seen = (req) => { const v = req.headers["x-seen"]; return /^\d+$/.test(v ?? "") ? v : refuse(428, "X-Seen is missing"); };
const next = "nextval('murmeow.version')";

async function store(c, rid, e, before) {
  const k = columns(e);
  if (e.record.id.toLowerCase() !== rid) refuse(400, "Another recording");
  const v = [rid, JSON.stringify(e), k.title, k.created_at, k.duration, k.source, k.favorite, k.tldr, k.transcript, k.search];
  const { rows } = before === "0"
    ? await c.query(`INSERT INTO murmeow.recordings (id, version, envelope, title, created_at, duration, source, favorite, tldr, transcript, search)
        VALUES ($1, ${next}, $2, $3, $4, $5, $6, $7, $8, $9, $10) ON CONFLICT DO NOTHING RETURNING version`, v)
    : await c.query(`UPDATE murmeow.recordings SET version = ${next}, envelope = $2, title = $3, created_at = $4, duration = $5, source = $6, favorite = $7,
        tldr = $8, transcript = $9, search = $10 WHERE id = $1 AND version = $11 RETURNING version`, [...v, before]);
  if (!rows.length) refuse(409, "Changed in the meantime");
  await c.query("DELETE FROM murmeow.deleted WHERE id = $1", [rid]);
  return rows[0].version;
}

async function bury(c, rid, before) {
  // Without a version, as from the page, whatever is there goes.
  const { rowCount } = await c.query("DELETE FROM murmeow.recordings WHERE id = $1 AND ($2::bigint IS NULL OR version = $2::bigint)", [rid, before]);
  if (!rowCount && (await c.query("SELECT 1 FROM murmeow.recordings WHERE id = $1", [rid])).rowCount) refuse(409, "Changed in the meantime");
  await c.query(`INSERT INTO murmeow.deleted (id, at) VALUES ($1, $2) ON CONFLICT (id) DO UPDATE SET at = EXCLUDED.at`, [rid, Date.now() / 1000]);
  await c.query(`SELECT ${next}`);
  await c.query("DELETE FROM murmeow.conflicts WHERE recording = $1", [rid]);
  const { rows } = await c.query("DELETE FROM murmeow.files WHERE recording = $1 RETURNING hash", [rid]);
  await c.query("DELETE FROM murmeow.file_parts p WHERE hash = ANY($1) AND NOT EXISTS (SELECT 1 FROM murmeow.files f WHERE f.hash = p.hash)", [rows.map((r) => r.hash)]);
}

async function envelope(c, rid, lock = false) {
  const { rows } = await c.query(`SELECT version, envelope FROM murmeow.recordings WHERE id = $1${lock ? " FOR UPDATE" : ""}`, [rid]);
  return rows[0] ?? refuse(404, "Not found");
}

const app = {
  /** Which library this is and what is in it. */
  async "GET look"(req, res) {
    const p = await db();
    const [l, r, d, f, v] = await Promise.all([
      p.query("SELECT id FROM murmeow.library"), p.query("SELECT id, version FROM murmeow.recordings"), p.query("SELECT id, at FROM murmeow.deleted"),
      p.query("SELECT recording, kind, hash FROM murmeow.files"), p.query("SELECT last_value FROM murmeow.version"),
    ]);
    const files = {};
    for (const x of f.rows) (files[x.recording] ??= {})[x.kind] = x.hash;
    await send(req, res, {
      murmeow: 1, library: l.rows[0].id, revision: Number(v.rows[0].last_value), part: PART, deleted: d.rows,
      recordings: r.rows.map((x) => ({ id: x.id, version: Number(x.version), ...files[x.id] })),
    });
  },

  /** Changes whenever anything does. */
  async "GET revision"(req, res) {
    await send(req, res, { revision: Number((await (await db()).query("SELECT last_value FROM murmeow.version")).rows[0].last_value) });
  },

  async "GET record"(req, res, q) { await send(req, res, (await envelope(await db(), id(q))).envelope); },
  async "PUT record"(req, res, q) {
    const rid = id(q), before = seen(req), e = await json(req);
    await send(req, res, { version: Number(await tx((c) => store(c, rid, e, before))) });
  },
  async "DELETE record"(req, res, q) {
    const rid = id(q), before = seen(req);
    await tx((c) => bury(c, rid, before));
    await send(req, res, {});
  },
  async "POST conflict"(req, res, q) {
    const rid = id(q), e = await json(req);
    columns(e);
    await (await db()).query("INSERT INTO murmeow.conflicts (recording, envelope) VALUES ($1, $2)", [rid, JSON.stringify(e)]);
    await send(req, res, {});
  },

  async "GET papers"(req, res, q) {
    const { rows } = await (await db()).query("SELECT key, version, paper FROM murmeow.papers WHERE shelf = $1", [shelf(q)]);
    await send(req, res, rows.map((r) => ({ key: r.key, version: Number(r.version), paper: JSON.parse(r.paper) })));
  },
  async "PUT paper"(req, res, q) {
    const s = shelf(q), k = shelf(q, "key"), before = seen(req), p = await json(req);
    if (typeof p?.version !== "number" || typeof p.modified !== "number") refuse(400, "Not a paper");
    const { rows } = before === "0"
      ? await (await db()).query(`INSERT INTO murmeow.papers (shelf, key, version, paper) VALUES ($1, $2, ${next}, $3) ON CONFLICT DO NOTHING RETURNING version`, [s, k, JSON.stringify(p)])
      : await (await db()).query(`UPDATE murmeow.papers SET version = ${next}, paper = $3 WHERE shelf = $1 AND key = $2 AND version = $4 RETURNING version`, [s, k, JSON.stringify(p), before]);
    if (!rows.length) refuse(409, "Changed in the meantime");
    await send(req, res, { version: Number(rows[0].version) });
  },

  // A file is named by the hash of what is in it: after a broken connection only the missing parts are sent.
  async "GET parts"(req, res, q) {
    const h = HASH.test(q.get("hash") ?? "") ? q.get("hash") : refuse(400, "Bad hash");
    const { rows } = await (await db()).query("SELECT n FROM murmeow.file_parts WHERE hash = $1 ORDER BY n", [h]);
    await send(req, res, rows.map((r) => r.n));
  },
  async "PUT part"(req, res, q) {
    const h = q.get("hash"), n = Number(q.get("n"));
    if (!HASH.test(h ?? "") || !Number.isInteger(n) || n < 0 || n > 100000) refuse(400, "Bad part");
    const data = await body(req, PART);
    if (!data.length) refuse(400, "Empty part");
    await (await db()).query("INSERT INTO murmeow.file_parts (hash, n, data) VALUES ($1, $2, $3) ON CONFLICT (hash, n) DO UPDATE SET data = EXCLUDED.data, at = now()", [h, n, data]);
    await send(req, res, {});
  },
  async "POST file"(req, res, q) {
    const rid = id(q), { kind, hash, size } = await json(req);
    if (!MIME[kind] || !HASH.test(hash ?? "") || !Number.isInteger(size) || size < 1) refuse(400, "Bad file");
    const p = await db(), sum = crypto.createHash("sha256"), count = Math.ceil(size / PART);
    let got = 0;
    for (let n = 0; n < count; n++) {
      const d = (await p.query("SELECT data FROM murmeow.file_parts WHERE hash = $1 AND n = $2", [hash, n])).rows[0]?.data;
      if (!d || (n < count - 1 && d.length !== PART)) refuse(409, "Parts are missing");
      got += d.length;
      sum.update(d);
    }
    if (got !== size || sum.digest("hex") !== hash) {
      await p.query("DELETE FROM murmeow.file_parts WHERE hash = $1 AND NOT EXISTS (SELECT 1 FROM murmeow.files WHERE hash = $1)", [hash]);
      refuse(409, "Arrived damaged");
    }
    await p.query(`INSERT INTO murmeow.files (recording, kind, hash, size) VALUES ($1, $2, $3, $4)
      ON CONFLICT (recording, kind) DO UPDATE SET hash = EXCLUDED.hash, size = EXCLUDED.size`, [rid, kind, hash, size]);
    // Earlier pictures, and uploads nobody has finished.
    await p.query("DELETE FROM murmeow.file_parts p WHERE at < now() - interval '2 days' AND NOT EXISTS (SELECT 1 FROM murmeow.files f WHERE f.hash = p.hash)");
    await send(req, res, {});
  },
};

Object.assign(app, {
  /** For the page: the plain notes, and how many locked ones there are. */
  async "GET notes"(req, res) {
    const { rows } = await (await db()).query("SELECT paper FROM murmeow.papers WHERE shelf = 'Notes'");
    const notes = rows.map((r) => unpack(JSON.parse(r.paper).value)).filter(Boolean);
    await send(req, res, {
      locked: notes.filter((n) => n.sealed).length,
      notes: notes.filter((n) => !n.sealed && n.text).map((n) => ({ id: n.id.toLowerCase(), title: n.text.title, body: n.text.body, pinned: !!n.pinned, modified: toISO(n.modified) })),
    });
  },

  async "GET pictures"(req, res) { await send(req, res, (await (await db()).query("SELECT id FROM murmeow.note_pictures")).rows.map((r) => r.id)); },
  async "GET picture"(req, res, q) {
    const { rows } = await (await db()).query("SELECT data FROM murmeow.note_pictures WHERE id = $1", [id(q)]);
    if (!rows.length) refuse(404, "Not found");
    // Never anything a browser would run: the bytes are the user's, but so is this address.
    res.setHeader("Content-Type", rows[0].data.subarray(0, 3).equals(Buffer.from([0xff, 0xd8, 0xff])) ? "image/jpeg" : "application/octet-stream");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader("Content-Length", rows[0].data.length);
    res.end(rows[0].data);
  },
  async "PUT picture"(req, res, q) {
    const p = id(q), data = await body(req, PART);
    if (!data.length) refuse(400, "Empty picture");
    // A picture never changes: another one has another name.
    await (await db()).query("INSERT INTO murmeow.note_pictures (id, data) VALUES ($1, $2) ON CONFLICT DO NOTHING", [p, data]);
    await send(req, res, {});
  },
  async "DELETE picture"(req, res, q) {
    await (await db()).query("DELETE FROM murmeow.note_pictures WHERE id = $1", [id(q)]);
    await send(req, res, {});
  },

  // MARK: Tokens

  async "GET tokens"(req, res, q, me) {
    const { rows } = await (await db()).query("SELECT id, name, rights, created, used FROM murmeow.tokens ORDER BY created");
    await send(req, res, rows.map((r) => ({ ...r, mine: r.id === me.id })));
  },
  /** Only for the key itself or the page: a token cannot make others. */
  async "POST token"(req, res, q, me) {
    if (me.kind === "token") refuse(403, "A token cannot make tokens");
    const { name, rights } = await json(req);
    if (typeof name !== "string" || !name.trim() || !["full", "read"].includes(rights)) refuse(400, "Bad token");
    const token = newToken();
    const { rows } = await (await db()).query("INSERT INTO murmeow.tokens (name, rights, hash) VALUES ($1, $2, $3) RETURNING id", [name.replaceAll("\0", "").trim().slice(0, 100), rights, hashToken(token)]);
    await send(req, res, { id: rows[0].id, token });
  },
  async "DELETE token"(req, res, q, me) {
    // Without a name it is the device itself that leaves.
    await (await db()).query("DELETE FROM murmeow.tokens WHERE id = $1", [q.has("id") ? id(q) : me.id ?? refuse(400, "Bad id")]);
    await send(req, res, {});
  },

  // MARK: Links

  async "GET shares"(req, res) {
    const p = await db();
    await p.query(`DELETE FROM murmeow.shares WHERE NOT (${alive})`);
    const { rows } = await p.query("SELECT id, created, expires, most, views, proof IS NOT NULL AS password FROM murmeow.shares ORDER BY created DESC");
    await send(req, res, rows);
  },
  async "PUT share"(req, res, q) {
    const s = id(q), { data, expires = null, most = null, proof = null } = await json(req);
    const bytes = typeof data === "string" ? Buffer.from(data, "base64") : refuse(400, "Bad link");
    if (!bytes.length || bytes.length > PART) refuse(bytes.length ? 413 : 400, "Bad size");
    if ((expires !== null && !(Number.isFinite(expires) && expires * 1000 > Date.now())) || (most !== null && !(Number.isInteger(most) && most > 0 && most <= 1e6)) || (proof !== null && !HASH.test(proof))) refuse(400, "Bad link");
    const { rowCount } = await (await db()).query("INSERT INTO murmeow.shares (id, data, expires, most, proof) VALUES ($1, $2, to_timestamp($3), $4, $5) ON CONFLICT DO NOTHING", [s, bytes, expires, most, proof && sha(proof)]);
    if (!rowCount) refuse(409, "There is one already");
    await send(req, res, {});
  },
  async "DELETE share"(req, res, q) {
    await (await db()).query("DELETE FROM murmeow.shares WHERE id = $1", [id(q)]);
    await send(req, res, {});
  },
});

const sha = (s) => crypto.createHash("sha256").update(s).digest("hex");
/** So many wrong passwords, and the link is closed for good. */
const WRONG = 20;
const alive = `(expires IS NULL OR expires > now()) AND (most IS NULL OR views < most) AND wrong < ${WRONG}`;

/** The one thing anybody may ask for. What is missing, too old or used up looks the same from outside. A plain visit to
    the address counts nothing, as programs that make previews of links come too. */
async function openShare(req, res, q) {
  const s = id(q), proof = (await json(req, LITTLE))?.proof ?? null;
  // The row is held while it is looked at, or guesses made at once would be counted as one.
  const data = await tx(async (c) => {
    const { rows } = await c.query(`SELECT data, proof FROM murmeow.shares WHERE id = $1 AND ${alive} FOR UPDATE`, [s]);
    if (!rows.length) return null;
    if (rows[0].proof) {
      if (typeof proof !== "string") return "password";
      if (!same(rows[0].proof, sha(proof))) { await c.query("UPDATE murmeow.shares SET wrong = wrong + 1 WHERE id = $1", [s]); return "wrong"; }
    }
    await c.query("UPDATE murmeow.shares SET views = views + 1, wrong = 0 WHERE id = $1", [s]);
    // Nothing is left of what will not be shown again.
    await c.query("DELETE FROM murmeow.shares WHERE id = $1 AND most IS NOT NULL AND views >= most", [s]);
    return rows[0].data;
  });
  if (!data) refuse(404, "Not found");
  if (typeof data === "string") return await send(req, res, { error: data }, 403);
  await send(req, res, { data: data.toString("base64") });
}

async function findToken(hash) {
  const p = await db(), { rows } = await p.query("SELECT id, rights, used < now() - interval '1 minute' OR used IS NULL AS stale FROM murmeow.tokens WHERE hash = $1", [hash]);
  if (rows[0]?.stale) await p.query("UPDATE murmeow.tokens SET used = now() WHERE id = $1", [rows[0].id]);
  return rows[0];
}

const findSession = async (hash) => (await (await db()).query("SELECT 1 FROM murmeow.sessions WHERE hash = $1 AND expires > now()", [hash])).rowCount > 0;

async function signIn(req, res) {
  const value = newSession(), p = await db();
  await p.query("DELETE FROM murmeow.sessions WHERE expires < now()");
  await p.query("INSERT INTO murmeow.sessions (hash, expires) VALUES ($1, now() + $2 * interval '1 day')", [hashSession(value), DAYS]);
  res.setHeader("Set-Cookie", sessionCookie(req, value));
}

async function signOut(req, res, hash) {
  if (hash) await (await db()).query("DELETE FROM murmeow.sessions WHERE hash = $1", [hash]);
  res.setHeader("Set-Cookie", sessionCookie(req));
}

/** Sound and pictures, for both. */
async function file(req, res, q) {
  const rid = id(q), kind = q.get("kind"), p = await db();
  if (!MIME[kind]) refuse(400, "Bad kind");
  const f = (await p.query("SELECT hash, size FROM murmeow.files WHERE recording = $1 AND kind = $2", [rid, kind])).rows[0] ?? refuse(404, "Not found");
  const size = Number(f.size), tag = `"${f.hash}"`;
  res.setHeader("Content-Type", MIME[kind]);
  res.setHeader("Accept-Ranges", "bytes");
  res.setHeader("ETag", tag);
  res.setHeader("Cache-Control", "private, no-cache");
  if (q.get("name")) res.setHeader("Content-Disposition", `attachment; filename*=UTF-8''${encodeURIComponent(q.get("name")).replace(/['()*]/g, (c) => "%" + c.charCodeAt(0).toString(16))}`);
  if (req.headers["if-none-match"] === tag) { res.statusCode = 304; return res.end(); }
  let from = 0, to = size - 1;
  const m = /^bytes=(\d*)-(\d*)$/.exec(req.headers.range ?? "");
  if (m && (m[1] || m[2])) {
    if (m[1]) { from = Number(m[1]); if (m[2]) to = Math.min(to, Number(m[2])); } else from = Math.max(0, size - Number(m[2]));
    if (from > to) { res.setHeader("Content-Range", `bytes */${size}`); refuse(416, "Out of range"); }
    // Less than was asked for is allowed, and players come back for the rest.
    to = Math.min(to, from + PART - 1);
    res.statusCode = 206;
    res.setHeader("Content-Range", `bytes ${from}-${to}/${size}`);
  }
  res.setHeader("Content-Length", to - from + 1);
  if (req.method === "HEAD") return res.end();
  for (let n = Math.floor(from / PART); n <= Math.floor(to / PART); n++) {
    const a = Math.max(from - n * PART, 0), b = Math.min(to - n * PART + 1, PART);
    const { rows } = await p.query("SELECT substring(data FROM $3::int FOR $4::int) AS data FROM murmeow.file_parts WHERE hash = $1 AND n = $2", [f.hash, n, a + 1, b - a]);
    // The headers are gone already: a broken connection is the only way left to say so.
    if (rows[0]?.data.length !== b - a) throw new Error(`part ${n} of ${f.hash} is missing`);
    if (res.destroyed) return;
    if (!res.write(rows[0].data)) await new Promise((ok) => { res.once("drain", ok); res.once("close", ok); });
  }
  res.end();
}

const web = {
  async "GET recordings"(req, res, q) {
    const s = fold(q.get("q") ?? "").trim().split(/\s+/).filter(Boolean).slice(0, 10), p = await db();
    const [r, v] = await Promise.all([
      p.query(`SELECT r.id, title, created_at, duration, source, favorite, tldr,
          EXISTS (SELECT 1 FROM murmeow.files f WHERE f.recording = r.id AND f.kind = 'audio') AS audio
        FROM murmeow.recordings r WHERE NOT EXISTS (SELECT 1 FROM unnest($1::text[]) w WHERE position(w IN search) = 0) ORDER BY created_at DESC`, [s]),
      p.query("SELECT last_value FROM murmeow.version"),
    ]);
    await send(req, res, { revision: Number(v.rows[0].last_value), recordings: r.rows });
  },
  async "GET recording"(req, res, q) {
    const p = await db(), rid = id(q), { envelope: e } = await envelope(p, rid);
    const files = (await p.query("SELECT kind FROM murmeow.files WHERE recording = $1", [rid])).rows.map((f) => f.kind);
    await send(req, res, { ...open(JSON.parse(e)), audio: files.includes("audio"), picture: files.includes("picture") });
  },
  async "PATCH recording"(req, res, q) {
    const rid = id(q), c = await json(req);
    await send(req, res, await tx(async (t) => {
      const r = await envelope(t, rid, true), e = change(JSON.parse(r.envelope), c);
      await store(t, rid, e, r.version);
      return open(e);
    }));
  },
  async "DELETE recording"(req, res, q) {
    const rid = id(q);
    await tx((c) => bury(c, rid, null));
    await send(req, res, {});
  },
  async "GET shelves"(req, res) {
    const { rows } = await (await db()).query("SELECT shelf, paper FROM murmeow.papers WHERE shelf IN ('Notebooks', 'Reminders')");
    const all = (s) => rows.filter((r) => r.shelf === s).map((r) => unpack(JSON.parse(r.paper).value)).filter(Boolean);
    const books = all("Notebooks"), same = (a, b) => String(a).toUpperCase() === String(b).toUpperCase();
    // A notebook may lie in another one: it is named in full, "Дом / Сад". Its own id is the shelf, and a ring ends where it began.
    const full = (n) => { const names = [], seen = new Set(); for (let x = n; x && !seen.has(x); x = x.parent && books.find((b) => same(b.id, x.parent))) { seen.add(x); names.unshift(x.name); } return names.join(" / "); };
    await send(req, res, {
      notebooks: books.map((n) => ({
        id: n.id, name: full(n), life: !!n.isLife,
        notes: (n.notes ?? []).map((e) => String(e.note).toLowerCase()),
        entries: (n.entries ?? []).map((e) => ({ recording: String(e.recording).toLowerCase(), chapter: e.chapter ? { text: e.chapter.text, time: e.chapter.time, year: e.chapter.year ?? null } : null })),
      })),
      reminders: all("Reminders").flat().filter((r) => r.status === "on" || r.status === "done")
        .map((r) => ({ id: r.id, recording: String(r.recording).toLowerCase(), who: r.who ?? "", text: r.text, at: toISO(r.at), done: r.status === "done" })),
    });
  },
};

export default async function handler(req, res) {
  try {
    const url = new URL(req.url, "http://localhost"), route = url.pathname.replace(/^\/api\//, "").replace(/\/$/, ""), name = `${req.method} ${route}`;
    res.setHeader("Cache-Control", "no-store");
    if (name === "POST login") {
      if (!isKey((await json(req, LITTLE))?.key)) refuse(401, "Wrong key");
      await signIn(req, res);
      return await send(req, res, {});
    }
    if (name === "POST open") return await openShare(req, res, url.searchParams);
    const w = (await who(req, findToken, findSession)) ?? refuse(401, "Sign in first");
    if (w.rights === "read" && !["GET", "HEAD"].includes(req.method)) refuse(403, "This token may only read");
    // Another site can make a browser send the cookie at most without this header.
    if (w.kind === "web" && !["GET", "HEAD"].includes(req.method) && req.headers["x-murmeow"] !== "1") refuse(403, "Not from the page");
    if (name === "POST logout") { await signOut(req, res, w.session); return await send(req, res, {}); }
    if (route === "file" && ["GET", "HEAD"].includes(req.method)) return await file(req, res, url.searchParams);
    const table = Object.hasOwn(web, name) ? web : Object.hasOwn(app, name) ? app : refuse(404, "Not found");
    await table[name](req, res, url.searchParams, w);
  } catch (e) {
    if (!e.status) console.error(req.method, req.url.split("?")[0], e);
    if (res.headersSent) return res.destroy();
    for (const h of ["Content-Length", "Content-Disposition", "ETag"]) res.removeHeader(h);
    // What is still on its way is not waited for.
    if (e.status === 413) res.setHeader("Connection", "close");
    await send(req, res, { error: e.status ? e.message : "Something went wrong on the server" }, e.status ?? 500);
  }
}
