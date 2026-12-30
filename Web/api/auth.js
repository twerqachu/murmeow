import crypto from "node:crypto";
import { begin, db, end, fromHere, handle, json, place, refuse, same, send, sha, signedIn, tx } from "./_base.js";

const b64 = (b) => Buffer.from(b).toString("base64url"), bytes = (s) => Buffer.from(String(s ?? ""), "base64url");
const key = () => { const k = process.env.MURMEOW_KEY ?? ""; return k.length >= 24 ? k : null; };

async function challenge(kind) {
  const c = b64(crypto.randomBytes(32));
  await db().query("DELETE FROM public.auth_challenges WHERE expires_at < now()");
  await db().query("INSERT INTO public.auth_challenges (challenge, kind, expires_at) VALUES ($1, $2, now() + interval '5 minutes')", [c, kind]);
  return c;
}

/** What the browser signed: made for this page, just now, and used once. */
async function client(req, data, type, kind) {
  let c;
  try { c = JSON.parse(bytes(data).toString("utf8")); } catch { refuse(400, "Bad Passkey answer"); }
  if (c.type !== type || c.origin !== place(req).origin) refuse(400, "The Passkey is for another address");
  const { rowCount } = await db().query("DELETE FROM public.auth_challenges WHERE challenge = $1 AND kind = $2 AND expires_at > now()", [String(c.challenge), kind]);
  if (!rowCount) refuse(400, "Too late, try again");
}

/** Nobody has made a key to the encrypted notes yet. */
const noKey = async (c = db()) => !(await c.query("SELECT 1 FROM public.passkeys WHERE wrapped_key IS NOT NULL")).rowCount;

const posts = {
  async "login-options"(req, res) {
    const { rows } = await db().query("SELECT id FROM public.passkeys");
    if (!rows.length) refuse(404, "There is no Passkey yet");
    send(res, { challenge: await challenge("login"), rpId: place(req).rpId, allowCredentials: rows.map((r) => ({ id: r.id, type: "public-key" })), userVerification: "preferred", timeout: 60000 });
  },
  async "login-verify"(req, res) {
    const { id, authenticatorData, clientDataJSON, signature } = await json(req);
    await client(req, clientDataJSON, "webauthn.get", "login");
    const k = (await db().query("SELECT id, public_key_spki, sign_count, wrapped_key FROM public.passkeys WHERE id = $1", [String(id)])).rows[0] ?? refuse(401, "Unknown Passkey");
    const d = bytes(authenticatorData);
    if (d.length < 37 || !d.subarray(0, 32).equals(Buffer.from(sha(place(req).rpId), "hex")) || !(d[32] & 1)) refuse(401, "The Passkey is for another address");
    const pub = crypto.createPublicKey({ key: Buffer.from(k.public_key_spki, "base64"), format: "der", type: "spki" });
    const signed = Buffer.concat([d, crypto.createHash("sha256").update(bytes(clientDataJSON)).digest()]);
    if (!crypto.verify("sha256", signed, pub, bytes(signature))) refuse(401, "Wrong signature");
    await db().query("UPDATE public.passkeys SET sign_count = greatest(sign_count, $2::int) WHERE id = $1", [k.id, d.readUInt32BE(33) | 0]);
    await begin(req, res);
    send(res, { wrappedKey: k.wrapped_key, first: await noKey() });
  },
  /** For an address the Passkeys were not made for, and for one's own computer. */
  async key(req, res) {
    const { key: said } = await json(req);
    if (!key() || !same(said, key())) refuse(401, "Wrong key");
    await begin(req, res);
    send(res, {});
  },
  /** The key to the encrypted notes, sealed by a Passkey that had none. One that is there is never replaced: the notes would be lost with it. */
  async "vault-key"(req, res) {
    if (!(await signedIn(req))) refuse(401, "Sign in first");
    const { id, wrappedKey, first } = await json(req);
    if (typeof id !== "string" || typeof wrappedKey !== "string" || !wrappedKey || wrappedKey.length > 2048) refuse(400, "Bad key");
    await tx(async (c) => {
      await c.query("LOCK TABLE public.passkeys IN SHARE ROW EXCLUSIVE MODE");
      if ((first && !(await noKey(c))) || !(await c.query("UPDATE public.passkeys SET wrapped_key = $2 WHERE id = $1 AND wrapped_key IS NULL", [id, wrappedKey])).rowCount) refuse(409, "There is a key already");
    });
    send(res, {});
  },
  async logout(req, res) { await end(req, res); send(res, {}); },
  // Only for who is in already: an empty table must not make the first visitor the owner.
  async "register-options"(req, res) {
    if (!(await signedIn(req))) refuse(401, "Sign in first");
    const n = (await db().query("SELECT count(*)::int AS n FROM public.passkeys")).rows[0].n + 1;
    send(res, {
      challenge: await challenge("register"), rp: { name: "Murmeow", id: place(req).rpId },
      user: { id: b64(`murmeow-${n}-${Date.now()}`), name: "murmeow", displayName: "Murmeow" }, pubKeyCredParams: [{ type: "public-key", alg: -7 }],
      authenticatorSelection: { residentKey: "required", requireResidentKey: true, userVerification: "preferred" }, timeout: 60000,
    });
  },
  async "register-verify"(req, res) {
    if (!(await signedIn(req))) refuse(401, "Sign in first");
    const { id, clientDataJSON, publicKeySpki, wrappedKey } = await json(req);
    await client(req, clientDataJSON, "webauthn.create", "register");
    let pub;
    try { pub = crypto.createPublicKey({ key: bytes(publicKeySpki), format: "der", type: "spki" }); } catch { refuse(400, "Bad Passkey"); }
    if (pub.asymmetricKeyType !== "ec" || typeof id !== "string" || !id) refuse(400, "Bad Passkey");
    const wrapped = typeof wrappedKey === "string" && wrappedKey.length <= 2048 ? wrappedKey : null;
    await db().query("INSERT INTO public.passkeys (id, public_key_spki, sign_count, label, wrapped_key) VALUES ($1, $2, 0, 'Murmeow', $3) ON CONFLICT (id) DO NOTHING", [id, bytes(publicKeySpki).toString("base64"), wrapped]);
    send(res, {});
  },
};

export default handle(async (req, res, q) => {
  if (req.method === "GET") {
    const n = (await db().query("SELECT count(*)::int AS n FROM public.passkeys")).rows[0].n;
    return send(res, { signedIn: await signedIn(req), passkey: n > 0, key: !!key() });
  }
  const what = q.get("action") ?? "";
  if (req.method !== "POST" || !Object.hasOwn(posts, what)) refuse(404, "Not found");
  fromHere(req);
  await posts[what](req, res);
});
