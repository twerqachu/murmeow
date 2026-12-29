import crypto from "node:crypto";
import { db, fromHere, handle, has, json, owner, refuse, same, send, tx } from "./_base.js";
import { now, pack, unpack } from "./_papers.js";
import { folder, relink, title } from "./_text.js";

const SEALED = "pumice:enc:";
const MOST = 50;
const docID = (q, n = "id") => { const v = q.get(n); return v && v.length <= 128 ? v : refuse(400, "Bad name"); };
/** The rules of Pumice's names: 128 signs, no two dots in a row, nothing empty between slashes. */
function newID(v) {
  const s = typeof v === "string" ? v : "";
  if (!s || s.length > 128 || /\.\.|[\p{Cc}]/u.test(s) || s.split("/").some((p) => !p.trim() || p !== p.trim())) refuse(400, "Bad name");
  return s;
}
const mode = (d) => (d.is_public ? "public" : d.share_mode);
const isPlain = (m) => m === "private_plain" || m === "public";

/** As Pumice does before it saves: not more often than every three minutes, and fifty at most. */
async function snapshot(c, id, always = false) {
  if (!(await has()).versions) return;
  const { rowCount } = await c.query(`INSERT INTO public.document_versions (doc_id, content, share_mode) SELECT id, content, share_mode FROM public.documents d WHERE id = $1
    AND ($2 OR NOT EXISTS (SELECT 1 FROM public.document_versions v WHERE v.doc_id = d.id AND v.created_at > now() - interval '3 minutes'))`, [id, always]);
  if (rowCount) await c.query("DELETE FROM public.document_versions WHERE doc_id = $1 AND id NOT IN (SELECT id FROM public.document_versions WHERE doc_id = $1 ORDER BY created_at DESC, id DESC LIMIT $2)", [id, MOST]);
}

/** What Pumice searches by is made again there. */
const forget = async () => (await has()).vectors.map((v) => `, ${v} = NULL`).join("");

/** In the app a rename and an edit that come together would be a note deleted and another one made: without its pin, its
    notebooks and its past. So the note is told its new name here, the way the app itself does it. */
async function tell(c, from, to) {
  const h = await has();
  if (!h.papers || !h.links) return;
  const link = (await c.query("SELECT note FROM murmeow.documents WHERE doc = $1", [from])).rows[0];
  if (!link) return;
  const row = (await c.query("SELECT key, paper FROM murmeow.papers WHERE shelf = 'Notes' AND lower(key) = $1 FOR UPDATE", [link.note])).rows[0];
  const note = row && unpack(row.paper);
  if (!note?.text || note.sealed) return;
  const step = crypto.createHash("sha256").update(`${note.text.title}\n${note.text.body}`).digest("hex").slice(0, 16);
  if (title(to) !== note.text.title) { note.steps = [...(note.steps ?? []).filter((s) => s !== step), step].slice(-100); note.text.title = title(to); }
  note.folder = folder(to);
  note.modified = Math.max(now(), note.modified ?? 0);
  await c.query("UPDATE murmeow.papers SET paper = $2, version = nextval('murmeow.version') WHERE shelf = 'Notes' AND key = $1", [row.key, pack(note, note.modified)]);
  await c.query("UPDATE murmeow.documents SET doc = $2 WHERE doc = $1", [from, to]);
}

async function revision() {
  const v = (await has()).papers ? "(SELECT last_value::text FROM murmeow.version)" : "''";
  return (await db().query(`SELECT count(*) || '/' || coalesce(max(updated_at)::text, '') || '/' || ${v} AS r FROM public.documents`)).rows[0].r;
}

async function pins() {
  const h = await has();
  if (!h.papers || !h.links) return { pinned: [], locked: 0 };
  try {
    const { rows } = await db().query(`SELECT m.doc, (n.note->>'pinned')::boolean AS pinned, n.note->>'sealed' IS NOT NULL AS sealed FROM
      (SELECT key, convert_from(decode(paper::json->>'value', 'base64'), 'UTF8')::json AS note FROM murmeow.papers WHERE shelf = 'Notes' AND paper::json->>'value' IS NOT NULL) n
      LEFT JOIN murmeow.documents m ON m.note::text = lower(n.key)`);
    return { pinned: rows.filter((r) => r.doc && r.pinned).map((r) => r.doc), locked: rows.filter((r) => r.sealed).length };
  } catch (e) { console.error("pins:", e.message); return { pinned: [], locked: 0 }; }
}

const gets = {
  async list(res) {
    const [r, p, { rows }] = await Promise.all([revision(), pins(), db().query(`SELECT id, updated_at AS at, share_mode, is_public, content LIKE '${SEALED}%' AS sealed, content = '' AS empty,
      CASE WHEN content NOT LIKE '${SEALED}%' AND id ~ '(^|/)Untitled( \\d+)?(\\.md)?$' THEN left(content, 300) END AS start,
      CASE WHEN content NOT LIKE '${SEALED}%' THEN substring(content from '!\\[[^]]*\\]\\((/api/img\\?id=[^)\\s]+)\\)') END AS picture FROM public.documents ORDER BY updated_at DESC`)]);
    const pinned = new Set(p.pinned);
    send(res, { revision: r, locked: p.locked, docs: rows.map((d) => ({ id: d.id, at: d.at, mode: mode(d), sealed: d.sealed, pinned: pinned.has(d.id), start: d.start ?? undefined, picture: d.picture ?? undefined })) });
  },
  async revision(res) { send(res, { revision: await revision() }); },
  /** Every word has to be there, in the name or in the text. */
  async q(res, q) {
    const words = q.get("q").trim().split(/\s+/).filter(Boolean).slice(0, 10).map((w) => `%${w.replace(/[\\%_]/g, "\\$&")}%`);
    if (!words.length) return send(res, { ids: [] });
    const { rows } = await db().query(`SELECT id FROM public.documents d WHERE lower(id) NOT LIKE '%.excalidraw' AND NOT EXISTS (SELECT 1 FROM unnest($1::text[]) w
      WHERE NOT (d.id ILIKE w OR (d.content NOT LIKE '${SEALED}%' AND d.content ILIKE w))) ORDER BY (d.id ILIKE $2) DESC, updated_at DESC LIMIT 100`, [words, words[0]]);
    send(res, { ids: rows.map((r) => r.id) });
  },
  async links(res, q) {
    const id = docID(q, "links"), names = [title(id), id.replace(/\.md$/i, ""), id].map((n) => n.toLowerCase());
    const { rows } = await db().query(`SELECT id, content FROM public.documents WHERE id <> $1 AND content NOT LIKE '${SEALED}%' AND strpos(content, '[[') > 0 AND strpos(lower(content), $2) > 0 ORDER BY updated_at DESC LIMIT 200`, [id, names[0]]);
    send(res, { ids: rows.filter((r) => [...r.content.matchAll(/\[\[([^\]|#\n]+)/g)].some((m) => names.includes(m[1].trim().toLowerCase()))).map((r) => r.id) });
  },
};

const read = async (id) => (await db().query("SELECT id, content, md5(content) AS print, share_mode, is_public, share_token, updated_at FROM public.documents WHERE id = $1", [id])).rows[0];

export default handle(async (req, res, q) => {
  if (req.method === "GET") {
    // Opened by a link: the one thing for which nobody has to sign in.
    if (q.has("h")) {
      const d = await read(docID(q));
      if (!d || isPlain(mode(d)) && mode(d) !== "public" || mode(d) === "private" || !same(d.share_token, q.get("h"))) refuse(404, "Not found");
      return send(res, { id: d.id, content: d.content, at: d.updated_at });
    }
    await owner(req);
    for (const n of Object.keys(gets)) if (q.has(n)) return gets[n](res, q);
    const d = (await read(docID(q))) ?? refuse(404, "Not found");
    return send(res, { id: d.id, content: d.content, print: d.print, mode: mode(d), at: d.updated_at });
  }
  fromHere(req);
  await owner(req);
  const id = docID(q), b = await json(req);

  if (req.method === "PUT") {
    if (typeof b.content !== "string" || b.content.includes("\0")) refuse(400, "Bad text");
    const sealed = b.content.startsWith(SEALED);
    if (b.print == null) {
      newID(id);
      if (sealed) refuse(400, "New notes are plain");
      const { rows } = await db().query("INSERT INTO public.documents (id, content, is_public, share_mode, updated_at) VALUES ($1, $2, FALSE, 'private_plain', now()) ON CONFLICT DO NOTHING RETURNING md5(content) AS print", [id, b.content]);
      return send(res, { print: (rows[0] ?? refuse(409, "There is one already", { taken: true })).print });
    }
    const more = await forget();
    return send(res, await tx(async (c) => {
      const d = (await c.query("SELECT content, md5(content) AS print, share_mode, is_public FROM public.documents WHERE id = $1 FOR UPDATE", [id])).rows[0] ?? refuse(404, "Not found");
      // Words of an encrypted note must not come back open, nor the other way round.
      if (sealed !== d.content.startsWith(SEALED)) refuse(409, "Encrypted in the meantime", { changed: true });
      if (d.print !== b.print) refuse(409, "Changed in the meantime", { changed: true });
      if (d.content === b.content) return { print: d.print };
      await snapshot(c, id);
      return (await c.query(`UPDATE public.documents SET content = $2, updated_at = now()${more} WHERE id = $1 RETURNING md5(content) AS print`, [id, b.content])).rows[0];
    }));
  }

  if (req.method === "PATCH") {
    const to = newID(b.id), more = await forget();
    await tx(async (c) => {
      const d = (await c.query("SELECT share_mode, is_public FROM public.documents WHERE id = $1 FOR UPDATE", [id])).rows[0] ?? refuse(404, "Not found");
      if (to === id) return;
      if (["public", "link"].includes(mode(d))) refuse(409, "Others know this note by its name", { open: true });
      if ((await c.query("SELECT 1 FROM public.documents WHERE id = $1", [to])).rowCount) refuse(409, "There is one already", { taken: true });
      await c.query(`UPDATE public.documents SET id = $2, updated_at = now()${more} WHERE id = $1`, [id, to]);
      if ((await has()).versions) await c.query("UPDATE public.document_versions SET doc_id = $2 WHERE doc_id = $1", [id, to]);
      await tell(c, id, to);
      const was = title(id), name = title(to);
      if (was === name || /[[\]|#\n]/.test(name)) return;
      const { rows } = await c.query(`SELECT id, content FROM public.documents WHERE content NOT LIKE '${SEALED}%' AND strpos(lower(content), $1) > 0 ORDER BY id FOR UPDATE`, [`[[${was.toLowerCase()}`]);
      for (const r of rows) {
        const text = relink(r.content, was, name);
        if (text === r.content) continue;
        await snapshot(c, r.id);
        await c.query(`UPDATE public.documents SET content = $2, updated_at = now()${more} WHERE id = $1`, [r.id, text]);
      }
    });
    const d = await read(to);
    return send(res, { id: to, print: d?.print });
  }

  if (req.method === "DELETE") {
    // The last text stays among the versions, so that it can be brought back in Pumice.
    await tx(async (c) => { await snapshot(c, id, true); await c.query("DELETE FROM public.documents WHERE id = $1", [id]); });
    return send(res, {});
  }
  refuse(405, "Not allowed");
});
