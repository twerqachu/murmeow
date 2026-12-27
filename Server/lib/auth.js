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

/** Compares without telling by the time it takes where the difference is. */
export { same };

export const isKey = (k) => typeof k === "string" && same(k, key());

const sign = (until) => crypto.createHmac("sha256", key()).update(`session:${until}`).digest("hex");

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

/** Who asks: `{ kind: "key" | "token" | "web", rights: "full" | "read", id }`, or null. `find` looks a token up by its hash.
    A new key signs everyone out: the cookie is signed with it. */
export async function who(req, find) {
  const bearer = /^Bearer (.+)$/.exec(req.headers.authorization ?? "")?.[1]?.trim();
  if (bearer) {
    if (bearer.startsWith("mt_")) {
      const t = await find(hashToken(bearer));
      return t ? { kind: "token", rights: t.rights, id: t.id } : null;
    }
    return isKey(bearer) ? { kind: "key", rights: "full" } : null;
  }
  const [until, mark] = (cookie(req) ?? "").split(".");
  if (!until || !mark || !(Number(until) > Date.now()) || !same(mark, sign(until))) return null;
  return { kind: "web", rights: "full" };
}

export function session(req, on) {
  const secure = req.socket?.encrypted || String(req.headers["x-forwarded-proto"] ?? "").split(",")[0] === "https";
  const until = Date.now() + DAYS * 864e5;
  return `${NAME}=${on ? `${until}.${sign(until)}` : ""}; Path=/; HttpOnly; SameSite=Strict; Max-Age=${on ? DAYS * 86400 : 0}${secure ? "; Secure" : ""}`;
}
