import crypto from "node:crypto";
import { db, fromHere, handle, json, owner, refuse, same, send, signedIn } from "./_base.js";

const TYPES = ["image/jpeg", "image/png", "image/gif", "image/webp", "image/avif"];

/** A picture of a note that was opened by a link, for who has the link. */
async function shared(req, id, picture) {
  let { doc, h } = Object.fromEntries(new URL(req.url, "http://localhost").searchParams);
  if (!h) try { ({ doc, h } = Object.fromEntries(new URL(req.headers.referer).searchParams)); } catch { return false; }
  if (!doc || !h) return false;
  const d = (await db().query("SELECT content, share_token FROM public.documents WHERE id = $1 AND share_mode IN ('link', 'public')", [doc])).rows[0];
  return !!d && same(d.share_token, h) && (picture.doc_id === doc || d.content.includes(id) || d.content.includes(encodeURIComponent(id)));
}

export default handle(async (req, res, q) => {
  if (req.method === "GET") {
    const id = q.get("id") ?? "", p = (await db().query("SELECT mime, data, doc_id FROM public.images WHERE id = $1", [id])).rows[0];
    if (!(await signedIn(req)) && !(p && (await shared(req, id, p)))) refuse(401, "Sign in first");
    if (!p) refuse(404, "Not found");
    // Never anything a browser would run.
    res.setHeader("Content-Type", TYPES.includes(p.mime) ? p.mime : "application/octet-stream");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader("Cache-Control", "private, max-age=3600");
    return res.end(p.data);
  }
  if (req.method !== "POST") refuse(405, "Not allowed");
  fromHere(req);
  await owner(req);
  const { mime, data, doc } = await json(req), bytes = Buffer.from(typeof data === "string" ? data : "", "base64");
  if (!TYPES.includes(mime) || !bytes.length) refuse(400, "Not a picture");
  if (bytes.length > 3e6) refuse(413, "Too large");
  const id = `${Date.now()}_${crypto.randomBytes(6).toString("hex")}.${mime.split("/")[1].replace("jpeg", "jpg")}`;
  await db().query("INSERT INTO public.images (id, mime, data, doc_id) VALUES ($1, $2, $3, $4)", [id, mime, bytes, String(doc ?? "").slice(0, 128)]);
  send(res, { url: `/api/img?id=${encodeURIComponent(id)}` });
});
