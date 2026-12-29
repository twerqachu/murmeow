import crypto from "node:crypto";
import pg from "pg";

// The database is shared with Pumice and the apps. Nothing here creates or alters a table: what is not there is done without.
let pool, known;

export function db() {
  if (!pool) {
    const url = process.env.DATABASE_URL_POOLED || process.env.DATABASE_URL || process.env.POSTGRES_URL;
    if (!url) refuse(503, "DATABASE_URL is not set");
    pool = new pg.Pool({ connectionString: url, max: 5, connectionTimeoutMillis: 10000 });
    pool.on("error", (e) => console.error("database:", e.message));
  }
  return pool;
}

export async function close() { await pool?.end(); pool = known = undefined; }

/** What this database has besides documents. Asked again until everything is there: the app may come to it later. */
export async function has() {
  if (known?.papers && known.links) return known;
  const { rows } = await db().query(`SELECT to_regclass('murmeow.papers') IS NOT NULL AS papers, to_regclass('murmeow.documents') IS NOT NULL AS links,
    to_regclass('public.document_versions') IS NOT NULL AS versions,
    ARRAY(SELECT column_name::text FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'documents' AND column_name IN ('embedding', 'embedding_semantic')) AS vectors`);
  return (known = rows[0]);
}

/** All or nothing. */
export async function tx(work) {
  const c = await db().connect();
  try {
    await c.query("BEGIN");
    const out = await work(c);
    await c.query("COMMIT");
    return out;
  } catch (e) {
    await c.query("ROLLBACK").catch(() => {});
    throw e;
  } finally { c.release(); }
}

export function refuse(status, message, more) { throw Object.assign(new Error(message), { status, more }); }

export function send(res, value, status = 200) {
  res.statusCode = status;
  res.setHeader("Content-Type", "application/json; charset=utf-8");
  res.setHeader("Cache-Control", "private, no-store");
  res.end(JSON.stringify(value));
}

/** Vercel has read the body already. */
export async function json(req) {
  let v;
  try {
    if (req.body !== undefined) v = typeof req.body === "string" ? JSON.parse(req.body || "{}") : req.body;
    else {
      const all = [];
      let size = 0;
      for await (const b of req) { if ((size += b.length) > 6e6) refuse(413, "Too large"); all.push(b); }
      v = JSON.parse(Buffer.concat(all).toString("utf8") || "{}");
    }
  } catch (e) { if (e.status) throw e; refuse(400, "Not JSON"); }
  return v && typeof v === "object" ? v : {};
}

export const handle = (work) => async (req, res) => {
  try { await work(req, res, new URL(req.url, "http://localhost").searchParams); } catch (e) {
    if (!e.status) console.error(req.method, req.url.split("?")[0], e);
    if (res.headersSent) return res.destroy();
    send(res, { error: e.status ? e.message : "Something went wrong on the server", ...e.more }, e.status ?? 500);
  }
};

export const sha = (s) => crypto.createHash("sha256").update(s).digest("hex");
export const same = (a, b) => typeof a === "string" && typeof b === "string" && a !== "" && crypto.timingSafeEqual(Buffer.from(sha(a)), Buffer.from(sha(b)));

// MARK: Who asks

const COOKIE = "pumice_session", DAYS = 30;
const https = (req) => String(req.headers["x-forwarded-proto"] ?? "").split(",")[0].trim() === "https" || !!req.socket?.encrypted;
const host = (req) => String(req.headers["x-forwarded-host"] || req.headers.host || "localhost").split(",")[0].trim();
export const place = (req) => ({ origin: `${https(req) ? "https" : "http"}://${host(req)}`, rpId: host(req).replace(/:\d+$/, "") });

function cookie(req) {
  for (const p of (req.headers.cookie ?? "").split(";")) { const [n, v] = p.trim().split("="); if (n === COOKIE) return v; }
}

/** The sessions are Pumice's own: whoever is signed in there stays signed in here. */
export async function signedIn(req) {
  const t = cookie(req);
  if (!t) return false;
  return (await db().query("SELECT 1 FROM public.sessions WHERE token_hash = $1 AND expires_at > now()", [sha(t)])).rowCount > 0;
}

export async function owner(req) { if (!(await signedIn(req))) refuse(401, "Sign in first"); }

/** Another site can make a browser send the cookie, but not say that it comes from here. */
export function fromHere(req) {
  const site = String(req.headers["sec-fetch-site"] ?? ""), origin = req.headers.origin;
  if ((site && !["same-origin", "none"].includes(site)) || (origin && origin !== place(req).origin) || req.headers["x-murmeow"] !== "1") refuse(403, "Not from the page");
}

const setCookie = (req, res, value, age) => res.setHeader("Set-Cookie", `${COOKIE}=${value}; HttpOnly; SameSite=Lax; Path=/; Max-Age=${age}${https(req) ? "; Secure" : ""}`);

export async function begin(req, res) {
  const t = crypto.randomBytes(32).toString("hex");
  await db().query("INSERT INTO public.sessions (token_hash, expires_at) VALUES ($1, now() + make_interval(days => $2))", [sha(t), DAYS]);
  setCookie(req, res, t, DAYS * 86400);
}

export async function end(req, res) {
  await db().query("DELETE FROM public.sessions WHERE token_hash = $1", [sha(cookie(req) ?? "")]);
  setCookie(req, res, "", 0);
}
