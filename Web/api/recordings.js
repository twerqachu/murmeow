import { db, handle, has, owner, refuse, send } from "./_base.js";
import { EPOCH } from "./_papers.js";

// The words of recordings, without their sound. An app puts them here only when its user has switched that on, see
// Common/App/Sync/RecordingText.swift. They are read here and never written.

const SHELF = "Recording texts";
const ALL = `(SELECT key, version, convert_from(decode(paper::json->>'value', 'base64'), 'UTF8')::jsonb AS r FROM murmeow.papers WHERE shelf = '${SHELF}' AND paper::json->>'value' IS NOT NULL)`;
/** For questions that look at a value more than once: without OFFSET 0 Postgres reads the whole recording again each time. */
const ONCE = ALL.replace(/\)$/, " OFFSET 0)");
const ID = /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const iso = (s) => new Date((Number(s) + EPOCH) * 1000).toISOString();
const card = (r) => ({ id: r.id, title: r.title, at: iso(r.created), duration: r.duration, typed: r.source === "typed", favorite: !!r.isFavorite, answers: r.answers ?? null, squares: r.squares ?? null });

export default handle(async (req, res, q) => {
  if (req.method !== "GET") refuse(405, "Not allowed");
  await owner(req);
  const there = (await has()).papers;
  if (q.has("id")) {
    if (!ID.test(q.get("id"))) refuse(400, "Bad name");
    const r = there && (await db().query(`SELECT r FROM ${ALL} x WHERE upper(key) = $1`, [q.get("id").toUpperCase()])).rows[0]?.r;
    if (!r) refuse(404, "Not found");
    return send(res, { ...card(r), short: r.short, summary: r.summary, tasks: r.tasks, moments: r.moments, tags: r.tags, said: r.said, promises: r.promises.map((p) => ({ ...p, due: p.due == null ? null : iso(p.due) })) });
  }
  /** Every word has to be there, as with the notes. */
  if (q.has("q")) {
    const words = q.get("q").trim().split(/\s+/).filter(Boolean).slice(0, 10).map((w) => `%${w.replace(/[\\%_]/g, "\\$&")}%`);
    if (!words.length || !there) return send(res, { ids: [] });
    const { rows } = await db().query(`SELECT r->>'id' AS id FROM ${ONCE} x, LATERAL (SELECT concat_ws(' ', r->>'title', r->>'short', r->>'summary', r->>'tasks', r->>'tags', (SELECT string_agg(l->>'text', ' ') FROM jsonb_array_elements(r->'said') l)) AS words) w
      WHERE NOT EXISTS (SELECT 1 FROM unnest($1::text[]) k WHERE words NOT ILIKE k) ORDER BY (r->>'title' ILIKE $2) DESC, (r->>'created')::float DESC LIMIT 100`, [words, words[0]]);
    return send(res, { ids: rows.map((r) => r.id) });
  }
  // Pictures make the list heavy, and mostly nothing has changed since it was last asked for.
  const version = there ? (await db().query("SELECT count(*) || '/' || coalesce(max(version), 0) AS v FROM murmeow.papers WHERE shelf = $1", [SHELF])).rows[0].v : "0/0";
  if (q.get("since") === version) return send(res, { version });
  const rows = there ? (await db().query(`SELECT r - 'said' AS r FROM ${ONCE} x ORDER BY (r->>'created')::float DESC`)).rows : [];
  send(res, { version, recordings: rows.map((x) => card(x.r)) });
});
