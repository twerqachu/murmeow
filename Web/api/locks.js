import { db, fromHere, handle, has, json, owner, refuse, send, tx } from "./_base.js";
import { EPOCH, keep, unpack } from "./_papers.js";

// Notes locked in the apps, as they lie here: sealed. Everything is opened in the browser, see public/js/locks.js, and
// neither the recovery code nor a key ever comes to this server.

const ID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
/** Two keys, each under the other: what opens one side opens the other as well. */
const SHELF = "Passkey";
const isSealedKey = (v) => typeof v === "string" && /^[A-Za-z0-9+/]{80}$/.test(v);

async function all() {
  if (!(await has()).papers) return { vaults: [], notes: [] };
  const { rows } = await db().query("SELECT shelf, key, paper FROM murmeow.papers WHERE shelf IN ('Note locks', 'Notes', $1)", [SHELF]);
  const of = (shelf) => rows.filter((r) => r.shelf === shelf).map((r) => unpack(r.paper)).filter((v) => v?.id);
  const links = new Map(of(SHELF).map((l) => [l.id.toUpperCase(), { key: l.key, master: l.master }]));
  return {
    vaults: of("Note locks").filter((v) => v.wrapped).map((v) => ({ id: v.id.toUpperCase(), wrapped: v.wrapped, replaces: v.replaces ?? [], link: links.get(v.id.toUpperCase()) ?? null })),
    notes: of("Notes").filter((n) => n.sealed && n.vault).map((n) => ({ id: n.id.toUpperCase(), of: (n.origin ?? n.id).toUpperCase(), vault: n.vault.toUpperCase(), sealed: n.sealed, pinned: !!n.pinned, at: new Date((Number(n.modified) + EPOCH) * 1000).toISOString() })),
  };
}

async function picture(id) {
  if (!ID.test(id)) refuse(400, "Bad name");
  if (!(await db().query("SELECT to_regclass('murmeow.note_pictures') IS NOT NULL AS there")).rows[0].there) refuse(404, "Not found");
  const r = (await db().query("SELECT encode(data, 'base64') AS data FROM murmeow.note_pictures WHERE id = $1::uuid", [id])).rows[0] ?? refuse(404, "Not found");
  return { data: r.data.replace(/\s/g, "") };
}

export default handle(async (req, res, q) => {
  await owner(req);
  if (req.method === "GET") return send(res, q.has("picture") ? await picture(q.get("picture")) : await all());
  if (req.method !== "POST") refuse(405, "Not allowed");
  fromHere(req);
  const { id, key, master } = await json(req);
  if (!ID.test(String(id)) || !isSealedKey(key) || !isSealedKey(master)) refuse(400, "Bad keys");
  if (!(await has()).papers) refuse(404, "Not found");
  await tx(async (c) => {
    if (!(await c.query("SELECT 1 FROM murmeow.papers WHERE shelf = 'Note locks' AND upper(key) = $1", [id.toUpperCase()])).rowCount) refuse(404, "Not found");
    await keep(c, SHELF, { id: id.toUpperCase(), key, master });
  });
  send(res, {});
});
