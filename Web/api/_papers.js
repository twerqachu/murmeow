import crypto from "node:crypto";
import { has } from "./_base.js";
import { folder } from "./_text.js";

// The apps keep notebooks and notes in `murmeow.papers`: JSON in Base64 in JSON. Common/Docs/PROTOCOL.md describes it.

/** Seconds since 2001, as the apps count. */
export const EPOCH = 978307200;
export const now = () => Date.now() / 1000 - EPOCH;

export const unpack = (paper) => { try { return JSON.parse(Buffer.from(JSON.parse(paper).value, "base64").toString("utf8")); } catch { return null; } };
export const pack = (value, modified = now()) => JSON.stringify({ version: 1, modified, value: Buffer.from(JSON.stringify(value)).toString("base64") });

/** What a name may be in a path of documents, as `NeonPlace.path`. */
export const path = (s) => s.split("/").map((p) => p.replace(/\p{Cc}/gu, "-").replace(/\.{2,}/g, "…").trim()).filter(Boolean).join("/");
/** The same notebook for the same path on every device, as `Notebook.id(path:)`. */
export function idOf(p) {
  const h = crypto.createHash("sha256").update(`murmeow-notebook:${p.normalize("NFC").toLowerCase()}`).digest("hex").toUpperCase();
  return [h.slice(0, 8), h.slice(8, 12), h.slice(12, 16), h.slice(16, 20), h.slice(20, 32)].join("-");
}
const same = (a, b) => String(a).toUpperCase() === String(b).toUpperCase();
/** The notebook one lies in, as `Notebook.places`: its own id or none is the shelf, and so is a ring. */
export function around(books, n) {
  const up = (x) => (x.parent && !same(x.parent, x.id) && books.find((b) => same(b.id, x.parent))) || null, first = up(n), seen = new Set([first]);
  for (let x = first; x; seen.add(x)) { x = up(x); if (x === n) return null; if (seen.has(x)) break; }
  return first;
}
/** Its name with those around it: "Дом / Сад". */
export const full = (books, n) => { const up = around(books, n); return up ? `${full(books, up)} / ${n.name}` : n.name; };
/** The notebook a path of documents belongs to. */
export const at = (books, p) => books.find((b) => same(b.id, idOf(p))) ?? books.find((b) => path(full(books, b)).toLowerCase() === path(p).toLowerCase());
/** "Дом / Сад", of which nobody has said where it lies, goes into "Дом" where there is one, as `NotebookStore.nested`. Only for looking: the app writes it down. */
export function nest(books) {
  const parts = (n) => path(n.name).split("/");
  for (const n of books.filter((b) => !b.parent && parts(b).length > 1).sort((a, b) => parts(a).length - parts(b).length)) {
    const all = parts(n);
    for (let k = all.length - 1; k > 0; k--) {
      const up = at(books, all.slice(0, k).join("/"));
      if (!up || up === n) continue;
      n.parent = up.id;
      if (!around(books, n)) { delete n.parent; continue; }
      n.name = all.slice(k).join(" / ");
      break;
    }
  }
  return books;
}
/** The same from nothing. */
export const fresh = (p, created = now()) => ({ id: idOf(p), name: p.split("/").join(" / "), isLife: false, created, entries: [], notes: [] });

const isOpen = (n) => n && !n.sealed;
/** The path by which a document still has to go into a notebook: the apps have not seen it yet, or not since it moved. */
export const due = (doc, note) => { const p = folder(doc); return p && (note === undefined || (isOpen(note) && note.folder && note.folder !== note.shelved)) ? p : ""; };

export async function notebooks(c, lock = false) {
  if (!(await has()).papers) return [];
  const { rows } = await c.query(`SELECT key, paper FROM murmeow.papers WHERE shelf = 'Notebooks'${lock ? " ORDER BY key FOR UPDATE" : ""}`);
  return rows.map((r) => unpack(r.paper)).filter((n) => n?.id && typeof n.name === "string");
}
export const keep = (c, shelf, value) => c.query(`INSERT INTO murmeow.papers (shelf, key, version, paper) VALUES ($1, $2, nextval('murmeow.version'), $3)
  ON CONFLICT (shelf, key) DO UPDATE SET version = EXCLUDED.version, paper = EXCLUDED.paper`, [shelf, String(value.id).toUpperCase(), pack(value)]);
