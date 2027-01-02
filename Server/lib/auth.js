import crypto from "node:crypto";

/** How long a browser stays signed in. */
export const DAYS = 90;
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

/** Compares without telling by the time it takes where the difference is. */
export { same };

export const isKey = (k) => typeof k === "string" && same(k, key());

/** A browser that signed in has a cookie nobody can guess. As with tokens only its hash is kept, so signing out ends it for
    good, and a new key ends all of them. */
export const newSession = () => crypto.randomBytes(32).toString("base64url");
export const hashSession = (s) => crypto.createHmac("sha256", key()).update(`session:${s}`).digest("hex");

function cookie(req) {
  for (const p of (req.headers.cookie ?? "").split(";")) {
    const [n, v] = p.trim().split("=");
    if (n === NAME) return v;
  }
}

/** A device, or something of the user's own, has a token instead of the key: it can be taken away alone. Only its hash is
    kept, and the hash is made with the key, so a new key ends every token as well. */
export const newToken = () => `mt_${crypto.randomBytes(32).toString("base64url")}`;
export const hashToken = (t) => crypto.createHmac("sha256", key()).update(`token:${t}`).digest("hex");

/** Who asks: `{ kind: "key" | "token" | "web", rights: "full" | "read", id }`, or null. `findToken` and `findSession`
    look one up by its hash. */
export async function who(req, findToken, findSession) {
  const bearer = /^Bearer (.+)$/.exec(req.headers.authorization ?? "")?.[1]?.trim();
  if (bearer) {
    if (bearer.startsWith("mt_")) {
      const t = await findToken(hashToken(bearer));
      return t ? { kind: "token", rights: t.rights, id: t.id } : null;
    }
    return isKey(bearer) ? { kind: "key", rights: "full" } : null;
  }
  const c = cookie(req), hash = c && hashSession(c);
  return hash && (await findSession(hash)) ? { kind: "web", rights: "full", session: hash } : null;
}

/** `value` is a new session, or nothing to take the cookie away. */
export function sessionCookie(req, value) {
  const secure = req.socket?.encrypted || String(req.headers["x-forwarded-proto"] ?? "").split(",")[0] === "https";
  return `${NAME}=${value ?? ""}; Path=/; HttpOnly; SameSite=Strict; Max-Age=${value ? DAYS * 86400 : 0}${secure ? "; Secure" : ""}`;
}
