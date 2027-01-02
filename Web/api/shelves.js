import crypto from "node:crypto";
import { db, fromHere, handle, has, json, owner, refuse, send, tx } from "./_base.js";
import { around, at, due, EPOCH, fresh, full, idOf, keep, nest, notebooks, now, path, unpack } from "./_papers.js";
import { folder, tags } from "./_text.js";

const iso = (s) => new Date((Number(s) + EPOCH) * 1000).toISOString();
const same = (a, b) => String(a).toLowerCase() === String(b).toLowerCase();

/** The little creature of a notebook without a cover, as `NotebookCover.seed`. */
const seed = (id) => [...Buffer.from(String(id).toUpperCase())].reduce((h, b) => Math.imul(h ^ b, 16777619) >>> 0, 2166136261) % 1000000;

/** Every notebook with the documents in it, also those the apps have yet to put there. */
async function shelf() {
  const h = await has(), books = (await notebooks(db())).map((n) => ({ ...n, docs: new Set() })), linked = new Map();
  if (h.papers && h.links) {
    const { rows } = await db().query(`SELECT m.note, m.doc, (n.note->>'folder') AS folder, (n.note->>'shelved') AS shelved, n.note->>'sealed' IS NOT NULL AS sealed FROM murmeow.documents m LEFT JOIN
      (SELECT key, convert_from(decode(paper::json->>'value', 'base64'), 'UTF8')::json AS note FROM murmeow.papers WHERE shelf = 'Notes' AND paper::json->>'value' IS NOT NULL) n ON lower(n.key) = m.note::text`);
    for (const r of rows) linked.set(r.doc, r);
  }
  const docs = new Map([...linked].map(([doc, r]) => [r.note, doc]));
  for (const b of books) for (const p of b.notes ?? []) { const d = docs.get(String(p.note).toLowerCase()); if (d) b.docs.add(d); }
  const { rows } = await db().query("SELECT id FROM public.documents WHERE strpos(id, '/') > 0 AND content NOT LIKE 'pumice:enc:%' ORDER BY id");
  for (const { id } of rows) {
    const was = linked.get(id)?.shelved, p = due(id, linked.get(id));
    if (!p) continue;
    if (was) at(books, was)?.docs.delete(id);
    let b = at(books, p);
    if (!b) books.push((b = { ...fresh(p), docs: new Set() }));
    b.docs.add(id);
  }
  return nest(books);
}

async function show(res) {
  const h = await has(), books = await shelf();
  const { rows } = h.papers ? await db().query("SELECT paper FROM murmeow.papers WHERE shelf = 'Reminders'") : { rows: [] };
  send(res, {
    notebooks: books.map((n) => ({
      id: n.id, name: n.name, full: full(books, n), parent: around(books, n)?.id ?? null, path: path(full(books, n)), life: !!n.isLife, cover: { seed: n.cover?.seed ?? seed(n.id), drawn: n.cover?.drawn ?? null }, stars: (n.entries ?? []).map((e) => e.recording),
      notes: [...n.docs],
      chapters: (n.entries ?? []).filter((e) => e.chapter).sort((a, b) => (a.chapter.year ?? Infinity) - (b.chapter.year ?? Infinity) || a.added - b.added || 0).map((e) => ({ time: e.chapter.time ?? "", text: String(e.chapter.text ?? "") })),
    })),
    reminders: rows.flatMap((r) => unpack(r.paper) ?? []).filter((r) => r && (r.status === "on" || r.status === "done") && Number.isFinite(r.at)).map((r) => ({ who: r.who ?? "", text: r.text, at: iso(r.at), done: r.status === "done" }))
      .sort((a, b) => a.done - b.done || a.at.localeCompare(b.at)),
  });
}

/** `inside` is the notebook it is made in. */
async function make(name, inside) {
  const p = path(name);
  if (!p || p.length > 100) refuse(400, "Bad name");
  if (!(await has()).papers) refuse(409, "The app has not been in this database yet");
  return tx(async (c) => {
    const books = await notebooks(c, true);
    if (inside) {
      const up = books.find((b) => same(b.id, inside)) ?? (await latent(c, inside)) ?? refuse(404, "Not found");
      if (!books.some((b) => same(b.id, up.id))) await keep(c, "Notebooks", up);
      const known = books.find((b) => path(b.name).toLowerCase() === p.toLowerCase() && same(around(books, b)?.id, up.id));
      if (known) return { id: known.id };
      const n = { ...fresh(p), id: crypto.randomUUID().toUpperCase(), name: name.trim(), parent: up.id };
      await keep(c, "Notebooks", n);
      return { id: n.id };
    }
    const there = at(books, p);
    if (there && path(full(books, there)).toLowerCase() === p.toLowerCase()) return { id: there.id };
    // Its id is taken where the one of that path has another name by now.
    const n = { ...fresh(p), ...(there && { id: crypto.randomUUID().toUpperCase() }), name: name.trim() };
    await keep(c, "Notebooks", n);
    return { id: n.id };
  });
}

/** A notebook that is shown for the documents of a path, before an app has made it. */
async function latent(c, id) {
  const { rows } = await c.query("SELECT id FROM public.documents WHERE strpos(id, '/') > 0 AND content NOT LIKE 'pumice:enc:%'");
  const p = rows.map((r) => folder(r.id)).find((p) => same(idOf(p), id));
  return p && fresh(p);
}

/** Puts a note into a notebook or takes it out, the way the apps do it. */
async function put(doc, id, inside) {
  const h = await has();
  if (!h.papers || !h.links) refuse(409, "The app has not been in this database yet");
  await tx(async (c) => {
    const link = (await c.query("SELECT note FROM murmeow.documents WHERE doc = $1", [doc])).rows[0];
    const row = link && (await c.query("SELECT paper FROM murmeow.papers WHERE shelf = 'Notes' AND lower(key) = $1 FOR UPDATE", [link.note])).rows[0], note = row && unpack(row.paper);
    // Until the app has seen it, a document has a path and nothing else.
    if (!note || note.sealed) refuse(409, "The app has not seen this note yet", { unseen: true });
    const books = await notebooks(c, true), key = link.note.toUpperCase(), changed = new Set(), add = (b) => { if (!(b.notes ?? []).some((p) => same(p.note, key))) { b.notes = [...(b.notes ?? []), { note: key, added: now() }]; changed.add(b); } };
    const drop = (b) => { if ((b.notes ?? []).some((x) => same(x.note, key))) { b.notes = b.notes.filter((x) => !same(x.note, key)); changed.add(b); } };
    const p = due(doc, note);
    if (p) {
      const old = note.shelved && at(books, note.shelved);
      if (old) drop(old);
      let b = at(books, p);
      if (!b) books.push((b = fresh(p, note.created)));
      add(b);
      note.shelved = note.folder;
      await keep(c, "Notes", note);
    }
    const b = books.find((x) => same(x.id, id)) ?? (await latent(c, id)) ?? refuse(404, "Not found");
    if (inside) add(b);
    else drop(b);
    for (const x of changed) await keep(c, "Notebooks", x);
  });
}

export default handle(async (req, res, q) => {
  if (req.method === "POST") {
    fromHere(req);
    await owner(req);
    const b = await json(req);
    if (typeof b.name === "string") return send(res, await make(b.name, typeof b.inside === "string" ? b.inside : null));
    if (typeof b.doc !== "string" || typeof b.notebook !== "string" || typeof b.inside !== "boolean") refuse(400, "Bad request");
    await put(b.doc, b.notebook, b.inside);
    return send(res, {});
  }
  if (req.method !== "GET") refuse(405, "Not allowed");
  await owner(req);
  if (!q.has("tags")) return show(res);
  const { rows } = await db().query("SELECT id, content FROM public.documents WHERE content NOT LIKE 'pumice:enc:%' AND lower(id) NOT LIKE '%.excalidraw' AND content LIKE '%#%' OR content LIKE '---%tags:%'");
  const all = {};
  for (const r of rows) for (const t of tags(r.content)) (all[t] ??= []).push(r.id);
  send(res, { tags: Object.entries(all).map(([name, docs]) => ({ name, docs })).sort((a, b) => b.docs.length - a.docs.length || a.name.localeCompare(b.name)) });
});
