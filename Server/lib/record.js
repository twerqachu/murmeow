// The app's own formats. Dates are seconds since 2001, and what the library keeps as JSON inside JSON is base64.
const EPOCH = 978307200;

export const now = () => Date.now() / 1000 - EPOCH;
export const toISO = (s) => new Date((Number(s) + EPOCH) * 1000).toISOString();

export const unpack = (b64) => {
  if (!b64) return null;
  try { return JSON.parse(Buffer.from(b64, "base64").toString("utf8")); } catch { return null; }
};
const pack = (v) => Buffer.from(JSON.stringify(v), "utf8").toString("base64");

/** Postgres takes no zero bytes in text. */
const clean = (s) => String(s ?? "").replaceAll("\0", "");
export const fold = (s) => clean(s).toLowerCase().replaceAll("ё", "е");

/** What lists, search and SQL need to know, taken from an envelope. Throws when it is none. */
export function columns(e) {
  const r = e?.record;
  if (e?.version !== 1 || typeof e.modified !== "number" || typeof r?.id !== "string" || typeof r.createdAt !== "number") {
    throw Object.assign(new Error("Not a recording of this version"), { status: 400 });
  }
  const t = unpack(r.transcript), a = unpack(r.analysis);
  const transcript = clean((t?.segments ?? []).map((s) => (s.speaker ? `${s.speaker}: ` : "") + String(s.text ?? "").trim()).join("\n"));
  const tldr = clean(a?.tldr);
  return {
    title: clean(r.title), created_at: toISO(r.createdAt), duration: Number(r.duration) || 0, source: clean(r.source), favorite: !!r.isFavorite,
    tldr, transcript, search: fold([r.title, tldr, ...(a?.summary ?? []), ...(a?.tags ?? []), transcript].join("\n")),
  };
}

/** For the page: everything unpacked. */
export function open(e) {
  const r = e.record;
  return {
    id: r.id.toLowerCase(), title: r.title, createdAt: toISO(r.createdAt), duration: r.duration, source: r.source, favorite: r.isFavorite,
    markers: r.markers ?? [], waveform: r.waveform ?? [], speaker: r.speaker ?? null,
    transcript: unpack(r.transcript), analysis: unpack(r.analysis), states: unpack(r.states) ?? {},
    promises: (unpack(r.promises) ?? []).map((p) => ({ ...p, due: p.due == null ? null : toISO(p.due) })),
  };
}

const KINDS = ["action", "follow_up", "promise"];

/** The changes the page can make. The time makes them win over what a device has not changed since. */
export function change(e, c) {
  const r = e.record;
  if (typeof c.title === "string" && c.title.trim()) { r.title = c.title.trim().slice(0, 500); r.hasCustomTitle = true; }
  if (typeof c.favorite === "boolean") r.isFavorite = c.favorite;
  if (c.done && KINDS.includes(c.done.kind) && typeof c.done.text === "string") {
    const all = unpack(r.states) ?? {};
    // As `ItemState.key` in the app does.
    const k = `${c.done.kind}:${c.done.text.trim().toLowerCase()}`;
    all[k] = { ...all[k], done: !!c.done.value };
    r.states = pack(all);
  }
  e.modified = now();
  return e;
}
