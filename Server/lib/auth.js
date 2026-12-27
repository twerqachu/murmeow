import crypto from "node:crypto";

const DAYS = 90;
const NAME = "murmeow";

function key() {
  const k = process.env.MURMEOW_KEY ?? "";
  if (k.length < 24) throw Object.assign(new Error("MURMEOW_KEY must have at least 24 characters"), { status: 503 });
  return k;
}

export function checkSetup() { key(); }

function same(a, b) {
  const h = (s) => crypto.createHash("sha256").update(String(s)).digest();
  return crypto.timingSafeEqual(h(a), h(b));
}

export const isKey = (k) => typeof k === "string" && same(k, key());

const sign = (until) => crypto.createHmac("sha256", key()).update(`session:${until}`).digest("hex");

function cookie(req) {
  for (const p of (req.headers.cookie ?? "").split(";")) {
    const [n, v] = p.trim().split("=");
    if (n === NAME) return v;
  }
}

/** "app" by the key, "web" by the cookie, or null. A new key signs everyone out: the cookie is signed with it. */
export function who(req) {
  const bearer = /^Bearer (.+)$/.exec(req.headers.authorization ?? "")?.[1];
  if (bearer) return isKey(bearer.trim()) ? "app" : null;
  const [until, mark] = (cookie(req) ?? "").split(".");
  if (!until || !mark || !(Number(until) > Date.now()) || !same(mark, sign(until))) return null;
  return "web";
}

export function session(req, on) {
  const secure = req.socket?.encrypted || String(req.headers["x-forwarded-proto"] ?? "").split(",")[0] === "https";
  const until = Date.now() + DAYS * 864e5;
  return `${NAME}=${on ? `${until}.${sign(until)}` : ""}; Path=/; HttpOnly; SameSite=Strict; Max-Age=${on ? DAYS * 86400 : 0}${secure ? "; Secure" : ""}`;
}
