import { clearDeviceVaultKey, cacheDeviceVaultKey, decryptEnvelope, deriveKekFromPrf, encryptContent, encryptLinkContent, ENC_LINK_PREFIX, generateMasterKey, isEncryptedContent, PRF_SALT, restoreDeviceVaultKey, unwrapMasterKey, wrapMasterKey, b64urlToBuf, bufToB64url } from "./crypto.js";
import { el, icon, locale, t } from "./dom.js";
import { editor } from "./editor.js";
import { markdown } from "./markdown.js";
import { backdrop, cover, drawing, HEAD, show as picture, sleeper, strip } from "./pixels.js";

// MARK: The server

let docs = [], books = [], reminding = [], locked = 0, revision = null, account = {}, vault = null;

async function api(path, { method = "GET", body, keepalive } = {}) {
  let r;
  try { r = await fetch(`/api/${path}`, { method, keepalive, headers: { "X-Murmeow": "1", ...(body && { "Content-Type": "application/json" }) }, body: body && JSON.stringify(body) }); } catch { throw new Error(t("No connection", "Нет связи")); }
  const a = await r.json().catch(() => ({}));
  if (r.ok) return a;
  const said = { 401: t("Sign in again", "Войдите ещё раз"), 404: t("It is not there any more", "Этого больше нет"), 413: t("Too large", "Слишком большой файл") }[r.status];
  throw Object.assign(new Error(path.startsWith("auth") || !said ? a.error ?? r.statusText : said), { ...a, status: r.status });
}
const doc = (id) => `doc?id=${encodeURIComponent(id)}`;

async function load() {
  const [a, b] = await Promise.all([api("doc?list=1"), api("shelves")]);
  ({ docs, locked, revision } = a);
  ({ notebooks: books, reminders: reminding } = b);
}

const titleOf = (id) => id.split("/").pop().replace(/\.md$/i, ""), folderOf = (id) => id.split("/").slice(0, -1).join("/");
const isUntitled = (s) => /^Untitled( \d+)?$/.test(s);
const isDrawing = (id) => /\.excalidraw$/i.test(id);
/** A note without a name is shown by its first words, as in the app. */
function nameOf(d) {
  const s = titleOf(d.id);
  if (!isUntitled(s)) return s;
  const first = (d.start ?? "").split("\n").map((l) => l.replace(/^\s*(?:#{1,6} |[-*+] \[[ xX]\] |[-*+] |\d+[.)] |> )/, "").replace(/!\[[^\]]*\]\([^)]*\)|[*`=~]{1,2}|\[\[|\]\]/g, "").trim()).find((l) => l && l !== "---");
  return first?.slice(0, 80) || t("Untitled", "Без названия");
}
/** What Pumice allows in a name. */
const clean = (s) => s.replace(/[/\p{Cc}]/gu, "-").replace(/\.{2,}/g, "…").trim();
function freeID(folder, title, ext = ".md", own = null) {
  const lead = folder ? `${folder}/` : "", taken = new Set(docs.map((d) => d.id.toLowerCase()));
  for (let n = 1; ; n++) {
    const tail = `${n > 1 ? ` ${n}` : ""}${ext}`, id = lead + ((clean(title) || "Untitled").slice(0, Math.max(1, 128 - lead.length - tail.length)).trim() + tail);
    if (id === own || !taken.has(id.toLowerCase())) return id;
  }
}
const find = (name) => { const n = name.toLowerCase().replace(/\.md$/, ""); return docs.find((d) => d.id.toLowerCase().replace(/\.md$/, "") === n) ?? docs.find((d) => titleOf(d.id).toLowerCase() === n.split("/").pop()); };

// MARK: Small things

const plural = (n, one, few, many) => (n % 10 === 1 && n % 100 !== 11 ? one : n % 10 > 1 && n % 10 < 5 && (n % 100 < 12 || n % 100 > 14) ? few : many);
const count = (n) => t(`${n} ${n === 1 ? "note" : "notes"}`, `${n} ${plural(n, "заметка", "заметки", "заметок")}`);
/** Whole calendar days: what was written last night is yesterday's. */
function age(date) {
  const day = (d) => Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()) / 864e5, a = new Date(date), b = new Date(), n = day(b) - day(a);
  const f = new Intl.RelativeTimeFormat(locale, { numeric: "auto" }), ago = (k, unit, one) => (k === 1 ? one : f.format(-k, unit));
  const months = (b.getFullYear() - a.getFullYear()) * 12 + b.getMonth() - a.getMonth() - (b.getDate() < a.getDate() ? 1 : 0);
  if (n < 1) return t("today", "сегодня");
  if (n < 7) return f.format(-n, "day");
  if (months > 11) return ago(Math.floor(months / 12), "year", t("a year ago", "год назад"));
  return months > 0 ? ago(months, "month", t("a month ago", "месяц назад")) : ago(Math.floor(n / 7), "week", t("a week ago", "неделю назад"));
}
let quiet;
const live = el("div", { class: "toast", role: "status", hidden: true });
function toast(text) {
  live.replaceChildren(drawing(HEAD, 20), el("span", {}, text));
  live.hidden = false;
  clearTimeout(quiet);
  quiet = setTimeout(() => { live.hidden = true; }, 3500);
}
const failed = (e) => { if (e?.name !== "NotAllowedError") toast(e?.message || String(e)); };
/** For what is done by a press: the button waits, and what goes wrong is said. */
const doing = (work) => async (e) => { const b = e?.currentTarget; if (b) b.disabled = true; try { await work(e); } catch (x) { failed(x); } finally { if (b) b.disabled = false; } };
const button = (name, onclick, { symbol, kind = "bordered" } = {}) => el("button", { type: "button", class: kind, onclick }, symbol && icon(symbol, 18), name);
const round = (name, symbol, onclick) => el("button", { type: "button", class: "round", "aria-label": name, title: name, onclick }, icon(symbol));

/** Resolves to what was typed, to true, or to null. */
function ask(title, { text, value, hint, ok = t("OK", "Готово"), danger = false, list } = {}) {
  return new Promise((done) => {
    const field = value === undefined ? null : el("input", { type: "text", value, placeholder: hint, "aria-label": title, maxlength: 100, list: list ? "known" : null });
    const d = el("dialog", { "aria-label": title }, el("form", { method: "dialog" }, el("h2", {}, title), text && el("p", { class: "quiet" }, text), field, list && el("datalist", { id: "known" }, list.map((v) => el("option", { value: v }))),
      el("div", { class: "row" }, el("button", { type: "button", class: "bordered", onclick: () => d.close() }, t("Cancel", "Отмена")), el("button", { value: "ok", class: danger ? "bordered danger" : "ink" }, ok))));
    d.addEventListener("close", () => { const v = d.returnValue === "ok" ? field?.value.trim() ?? true : null; d.remove(); done(v); });
    d.addEventListener("click", (e) => { if (e.target === d) d.close(); });
    document.body.append(d);
    d.showModal();
    field?.select();
  });
}
function menu(anchor, items) {
  document.querySelector(".menu.over")?.remove();
  const m = el("div", { class: "menu over", role: "menu" }, items.filter(Boolean).map(([name, symbol, act, danger]) => el("button", { type: "button", role: "menuitem", class: danger ? "danger" : null, onclick: () => { close(); act(); } }, icon(symbol, 20), name)));
  const close = () => { m.remove(); removeEventListener("pointerdown", away, true); removeEventListener("keydown", press, true); };
  const away = (e) => { if (!m.contains(e.target)) close(); };
  const press = (e) => {
    const all = [...m.children], i = all.indexOf(document.activeElement);
    if (e.key === "Escape" || e.key === "Tab") { e.stopPropagation(); close(); anchor.focus(); }
    if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); all.at((i + (e.key === "ArrowDown" ? 1 : -1)) % all.length).focus(); }
  };
  const b = anchor.getBoundingClientRect();
  m.style.top = `${b.bottom + 6}px`;
  m.style.right = `${Math.max(12, document.documentElement.clientWidth - b.right)}px`;
  document.body.append(m);
  m.firstChild.focus();
  addEventListener("pointerdown", away, true);
  addEventListener("keydown", press, true);
}

// MARK: Pages

const main = el("main"), bar = el("nav", { class: "bar", "aria-label": t("Sections", "Разделы") }), places = new Map();
let page = null, tab = "feed", drawn = 0;
const here = () => location.pathname + location.search;
const href = (o) => `/?${new URLSearchParams(o)}`;

async function go(to, { replace = false } = {}) {
  if (!(await leave())) return;
  places.set(here(), { y: scrollY, n: page?.shown });
  history[replace ? "replaceState" : "pushState"]({ inside: !replace || history.state?.inside }, "", to);
  await render(true);
}
/** What is written is saved before the page is left. */
async function leave() {
  try { await page?.leave?.(); return true; } catch (e) {
    failed(e);
    return !!(await ask(t("The note is not saved", "Заметка не сохранена"), { text: e.message, ok: t("Leave anyway", "Всё равно уйти"), danger: true }));
  }
}
const back = async () => { if (history.state?.inside) history.back(); else go("/"); };
let last = here();
addEventListener("popstate", async () => {
  const to = here(), state = history.state;
  places.set(last, { y: scrollY, n: page?.shown });
  if (to === last) return;
  if (!(await leave())) { history.pushState(state, "", last); return; }
  render();
});
document.addEventListener("click", (e) => {
  const a = e.target.closest?.("a[data-in]");
  if (!a || e.metaKey || e.ctrlKey || e.shiftKey || e.button) return;
  e.preventDefault();
  go(a.getAttribute("href"));
});

async function render(fresh = false) {
  const q = new URLSearchParams(location.search), n = ++drawn, at = fresh ? null : places.get(here());
  last = here();
  page = { shown: at?.n };
  const id = q.get("doc") ?? q.get("id");
  try {
    const view = id ? await note(id, q.get("edit") === "1") : q.has("new") ? write(q) : q.has("sealed") ? sealed() : q.has("tag") ? await tag(q.get("tag")) : q.has("notebook") ? notebook(q.get("notebook")) : q.has("reminders") ? reminders() : await tabs[(tab = Object.hasOwn(tabs, q.get("tab")) ? q.get("tab") : "feed")]();
    if (n !== drawn) return;
    main.replaceChildren(...[view].flat());
  } catch (e) {
    if (n !== drawn) return;
    if (e.status === 401) return start();
    main.replaceChildren(top(""), empty(e.message, button(t("To the feed", "В ленту"), () => go("/"))));
  }
  drawBar(!!page.keys);
  scrollTo(0, at?.y ?? 0);
  document.title = page.title ? `${page.title} – Murmeow` : "Murmeow";
  page.ready?.();
}
/** The lists again, when something has changed somewhere else. */
async function refresh() {
  if (document.hidden || !account.signedIn) return;
  try {
    if ((await api("doc?revision=1")).revision === revision) return;
    await load();
    if (page?.leave || document.querySelector("dialog, .menu.over") || document.activeElement?.matches("input[type=search]")) return;
    places.set(here(), { y: scrollY, n: page?.shown });
    await render();
  } catch { /* the next time */ }
}
setInterval(refresh, 20000);
document.addEventListener("visibilitychange", () => (document.hidden ? page?.hide?.() : refresh()));
addEventListener("beforeunload", (e) => { if (page?.unsaved?.()) e.preventDefault(); });

function drawBar(hidden) {
  const q = new URLSearchParams(location.search);
  bar.hidden = hidden;
  const items = [["feed", "feed", t("Feed", "Лента")], ["books", "books", t("Notebooks", "Блокноты")], ["you", "person", t("About you", "О вас")]];
  bar.replaceChildren(el("div", { class: "tabs" }, items.map(([k, symbol, name]) => el("a", { href: k === "feed" ? "/" : href({ tab: k }), "data-in": "", "aria-current": tab === k ? "page" : null }, icon(symbol, 26), name))),
    el("a", { class: "plus", href: href({ new: "1", ...(q.get("notebook") && { book: q.get("notebook") }) }), "data-in": "", "aria-label": t("New note", "Новая заметка"), title: t("New note", "Новая заметка") }, icon("plus", 26)));
}

/** The bar over a page that is opened from another one: the title comes into it once the big one has gone. */
function top(title, ...actions) {
  const small = el("span", { class: "small", "aria-hidden": "true" }, title), head = el("header", { class: "top" }, round(t("Back", "Назад"), "back", back), small, el("div", { class: "actions" }, actions));
  page.title = title;
  page.ready = () => {
    const big = main.querySelector(".title");
    if (big) new IntersectionObserver(([e]) => head.classList.toggle("on", !e.isIntersecting && e.boundingClientRect.top < 60), { rootMargin: "-56px 0px 0px" }).observe(big);
  };
  return head;
}
const empty = (text, ...more) => el("div", { class: "empty" }, sleeper(), el("p", { class: "quiet" }, text), more);

function row(d) {
  return el("a", { class: "item-row", href: href({ doc: d.id }), "data-in": "" }, backdrop(d.id), el("span", { class: "meta" }, icon(d.sealed ? "lock" : isDrawing(d.id) ? "edit" : "note", 15), el("time", { datetime: d.at, title: new Date(d.at).toLocaleString(locale) }, age(d.at)), d.pinned && el("span", { title: t("Pinned", "Закреплена") }, icon("pin", 14))), el("strong", {}, nameOf(d)));
}
/** Twenty at a time, and more when the end comes into sight. */
function rows(all) {
  const list = el("div", { class: "rows" }), end = el("div", { class: "end" }), mine = page;
  let n = 0;
  const more = (to) => { list.append(...all.slice(n, to).map(row)); mine.shown = n = Math.min(all.length, to); if (n >= all.length) { watch.disconnect(); end.remove(); } };
  const watch = new IntersectionObserver((e) => { if (e.at(-1).isIntersecting) more(n + 20); }, { rootMargin: "600px" });
  watch.observe(end);
  more(Math.max(20, mine.shown ?? 0));
  return [list, end];
}
const tile = (to, symbol, name) => el("a", { class: "tile", href: href(to), "data-in": "" }, icon(symbol, 26), el("strong", {}, name));
const newNote = () => button(t("Write", "Написать"), () => go(href({ new: "1" })), { symbol: "pencil", kind: "ink" });

const holding = (id) => books.filter((b) => b.notes.includes(id));
const bookOf = (id) => books.find((b) => b.id === id);
const pinnedFirst = (all) => [...all].sort((a, b) => b.pinned - a.pinned);

const tabs = {
  feed() {
    const notes = localStorage.getItem("section") === "notes", open = docs.filter((d) => !d.sealed);
    const choose = (v) => () => { localStorage.setItem("section", v); page.shown = 0; places.delete(here()); render(true); };
    const part = (v, name) => el("button", { type: "button", role: "radio", "aria-checked": String(notes === (v === "notes")), onclick: choose(v) }, name);
    const shown = notes ? pinnedFirst(open) : open, full = notes ? books.filter((b) => b.notes.length) : [], closed = notes && (locked > 0 || docs.some((d) => d.sealed));
    return [el("h1", { class: "hidden" }, "Murmeow"), strip(), el("div", { class: "column" }, el("div", { class: "segments", role: "radiogroup", "aria-label": t("Show", "Показывать") }, part("all", t("All", "Всё")), part("notes", t("Notes", "Заметки"))),
      full.length || closed ? el("div", { class: "tiles" }, full.map((b) => tile({ notebook: b.id }, "books", b.name)), closed && tile({ sealed: "1" }, "lock", t("Locked", "Закрытые"))) : null),
      shown.length ? rows(shown) : closed ? null : empty(t("Nothing here yet", "Здесь пока пусто"), newNote())].filter(Boolean).flat();
  },
  books() {
    page.title = t("Notebooks", "Блокноты");
    return el("div", { class: "column" }, el("h1", { class: "title" }, page.title), el("div", { class: "books" }, books.map((n) => el("a", { class: "book", href: href({ notebook: n.id }), "data-in": "" }, cover(n.cover, n.stars), el("span", {}, el("small", {}, inside(n)), el("strong", {}, n.name)))),
      el("button", { type: "button", class: "book new", onclick: async () => { const id = await makeBook(); if (id) go(href({ notebook: id })); } }, icon("plus", 26), t("New notebook", "Новый блокнот"))));
  },
  async you() {
    page.title = t("About you", "О вас");
    const found = el("div"), rest = el("div"), field = el("input", { type: "search", placeholder: t("Search the notes", "Искать в заметках"), "aria-label": t("Search", "Поиск"), value: page.q ?? "", enterkeyhint: "search" });
    let wait, turn = 0;
    const search = async () => {
      const q = field.value.trim(), n = ++turn;
      rest.hidden = !!q;
      if (!q) return found.replaceChildren();
      try {
        const { ids } = await api(`doc?q=${encodeURIComponent(q)}`);
        if (n !== turn) return;
        const all = ids.map((id) => docs.find((d) => d.id === id)).filter(Boolean);
        found.replaceChildren(...(all.length ? [el("div", { class: "rows" }, all.map(row))] : [empty(t("Nothing found", "Ничего не нашлось"))]));
      } catch (e) { failed(e); }
    };
    field.addEventListener("input", () => { clearTimeout(wait); wait = setTimeout(search, 250); });
    const line = (symbol, name, act) => el(typeof act === "string" ? "a" : "button", { class: "line", ...(typeof act === "string" ? { href: act, "data-in": "" } : { type: "button", onclick: doing(act) }) }, icon(symbol, 20), el("span", {}, name), icon("next", 14));
    const tags = el("div", { class: "tags" });
    api("shelves?tags=1").then((a) => tags.replaceChildren(...a.tags.slice(0, 60).map((x) => el("a", { class: "bordered", href: href({ tag: x.name }), "data-in": "" }, `#${x.name}`, el("span", { class: "quiet" }, String(x.docs.length)))))).catch(() => {});
    rest.append(tags, el("div", { class: "lines" }, line("calendar", t("Reminders", "Напоминания"), href({ reminders: "1" })), line("lock", t("Locked notes", "Закрытые заметки"), href({ sealed: "1" })),
      window.PublicKeyCredential && line("key", t("Add a Passkey for this address", "Добавить Passkey для этого адреса"), addPasskey), line("out", t("Sign out", "Выйти"), signOut)),
    el("p", { class: "quiet note-small" }, t("This is the short version for the browser. Recording, conversations and reminders live in the app.", "Это короткая версия для браузера. Записи, разговоры и напоминания живут в приложении.")));
    return [el("div", { class: "column" }, el("h1", { class: "title" }, page.title), field), found, el("div", { class: "column" }, rest)];
  },
};
const inside = (n) => [n.notes.length && count(n.notes.length), n.stars.length && t(`${n.stars.length} in the app`, `${n.stars.length} ${plural(n.stars.length, "запись", "записи", "записей")}`)].filter(Boolean).join(" · ") || t("Empty", "Пусто");

/** Asks for a name; the id of the notebook, or nothing. */
async function makeBook() {
  const name = await ask(t("New notebook", "Новый блокнот"), { value: "", hint: t("Name", "Название"), ok: t("Create", "Создать") });
  if (!name) return;
  try { const { id } = await api("shelves", { method: "POST", body: { name } }); await load(); return id; } catch (e) { failed(e); }
}
/** Which notebooks a note lies in: a tick is a change at once. */
function shelve(id) {
  return new Promise((done) => {
    let at = id;
    const list = el("div", { class: "ticks" }), d = el("dialog", { "aria-label": t("Notebooks", "Блокноты") }, el("form", { method: "dialog" }, el("h2", {}, t("Notebooks", "Блокноты")), list,
      el("div", { class: "row" }, el("button", { type: "button", class: "bordered", onclick: doing(async () => { const b = await makeBook(); if (b) { await put(b, true); draw(); } }) }, t("New…", "Новый…")), el("button", { class: "ink" }, t("Done", "Готово")))));
    const put = async (book, on) => {
      try { await api("shelves", { method: "POST", body: { doc: at, notebook: book, inside: on } }); } catch (e) {
        if (!e.unseen) throw e;
        // A new note is known by its path alone until an app has seen it: it moves to where the notebook's notes lie.
        at = await rename(at, on ? bookOf(book).path : "", titleOf(at));
      }
      await load();
    };
    const draw = () => list.replaceChildren(...(books.length ? books.map((b) => {
      const box = el("input", { type: "checkbox", checked: b.notes.includes(at) || null, onchange: async () => { box.disabled = true; try { await put(b.id, box.checked); } catch (e) { failed(e); } draw(); } });
      return el("label", {}, box, el("span", {}, b.name));
    }) : [el("p", { class: "quiet" }, t("No notebooks yet", "Блокнотов пока нет"))]));
    draw();
    d.addEventListener("close", () => { d.remove(); done(at); });
    d.addEventListener("click", (e) => { if (e.target === d) d.close(); });
    document.body.append(d);
    d.showModal();
  });
}
async function tag(name) {
  const { tags } = await api("shelves?tags=1"), ids = new Set(tags.find((x) => x.name === name)?.docs);
  return [top(`#${name}`), el("div", { class: "column" }, el("h1", { class: "title" }, `#${name}`)), ...rows(docs.filter((d) => ids.has(d.id)))];
}
function reminders() {
  const all = reminding, name = t("Reminders", "Напоминания");
  return [top(name), el("div", { class: "column" }, el("h1", { class: "title" }, name), all.length ? el("div", { class: "lines" }, all.map((r) => el("div", { class: r.done ? "line done" : "line" }, icon("calendar", 20), el("span", {}, r.text, el("small", { class: "quiet" }, new Date(r.at).toLocaleString(locale, { dateStyle: "medium", timeStyle: "short" })))))) : empty(t("No reminders", "Напоминаний нет")))];
}
function notebook(id) {
  const n = bookOf(id);
  if (!n) throw new Error(t("The notebook is gone", "Блокнот удалён"));
  const own = pinnedFirst(docs.filter((d) => n.notes.includes(d.id)));
  return [top(n.name), el("div", { class: "column" }, el("div", { class: "face" }, el("div", { class: "book" }, cover(n.cover, n.stars)), el("div", {}, el("small", { class: "quiet" }, inside(n)), el("h1", { class: "title" }, n.name))),
    n.chapters.map((c) => el("section", { class: "chapter" }, c.time && el("small", { class: "quiet" }, c.time), markdown(c.text))), own.length || n.chapters.length ? null : empty(n.stars.length ? t("What is recorded here is in the app", "Записи этого блокнота — в приложении") : t("Nothing here yet", "Здесь пока пусто"), button(t("Write", "Написать"), () => go(href({ new: "1", book: n.id })), { symbol: "pencil", kind: "ink" }))), own.length ? el("div", { class: "rows" }, own.map(row)) : null].filter(Boolean);
}
function sealed() {
  const all = docs.filter((d) => d.sealed), name = t("Locked", "Закрытые");
  return [top(name), el("div", { class: "column" }, el("h1", { class: "title" }, name),
    all.length && !vault ? el("div", { class: "card" }, el("p", {}, t("These notes are encrypted. Your Passkey opens them in this browser; the server cannot.", "Эти заметки зашифрованы. Их открывает ваш Passkey в этом браузере, сервер прочитать их не может.")), button(t("Open", "Открыть"), doing(async () => { await unlock(); render(); }), { symbol: "unlock", kind: "ink" })) : null,
    locked ? el("p", { class: "quiet" }, t(`Locked in the app: ${locked}. They open only there.`, `Закрыто в приложении: ${locked}. Они открываются только там.`)) : null),
  ...(all.length ? rows(all) : locked ? [] : [empty(t("Nothing is locked", "Закрытых заметок нет"))])].filter(Boolean);
}

// MARK: A note

/** The words of a note, opened if they are encrypted. */
async function open(id) {
  const d = await api(doc(id)), isSealed = isEncryptedContent(d.content);
  if (!isSealed) return { id, print: d.print, mode: d.mode, at: d.at, body: d.content };
  const o = await decryptEnvelope(d.content, vault);
  return { id, print: d.print, mode: d.mode, at: d.at, body: o.plaintext, sealed: true, linkKey: o.linkKey, isLink: d.content.startsWith(ENC_LINK_PREFIX) };
}
/** Never less encrypted than it was. */
const packed = async (n, body) => (!n.sealed ? body : n.isLink ? (await encryptLinkContent(body, vault, n.linkKey)).envelope : encryptContent(body, vault));
const relist = (id, change) => { const d = docs.find((x) => x.id === id); if (d) Object.assign(d, change); docs.sort((a, b) => b.at.localeCompare(a.at)); };

async function note(id, editing) {
  let n;
  try { n = await open(id); } catch (e) {
    if (e.code !== "LOCKED" && e.name !== "OperationError") throw e;
    return [top(titleOf(id)), el("div", { class: "column" }, el("h1", { class: "title" }, titleOf(id)), el("div", { class: "card" }, el("p", {}, e.code === "LOCKED" ? t("This note is encrypted.", "Эта заметка зашифрована.") : t("This key does not open the note.", "Этот ключ не подходит к заметке.")), button(t("Open", "Открыть"), doing(async () => { await unlock(); render(); }), { symbol: "unlock", kind: "ink" })))];
  }
  if (editing && !isDrawing(id)) return write(new URLSearchParams(), n);
  const name = nameOf({ id, start: n.sealed ? "" : n.body });
  const text = el("div"), dots = round(t("More", "Ещё"), "more", () => menu(dots, [!n.sealed && [t("Notebooks", "Блокноты"), "books", move], [t("Copy the text", "Скопировать текст"), "copy", copy], navigator.share && [t("Share", "Поделиться"), "link", () => navigator.share({ title: name, text: n.body }).catch(() => {})], [t("Delete", "Удалить"), "trash", remove, true]]));
  const copy = async () => { try { await navigator.clipboard.writeText(n.body); toast(t("Copied", "Скопировано")); } catch (e) { failed(e); } };
  const move = async () => { const to = await shelve(id); await (to === id ? render() : go(href({ doc: to }), { replace: true })); };
  const remove = async () => {
    if (!(await ask(t("Delete the note for good?", "Удалить заметку навсегда?"), { text: n.mode === "public" || n.mode === "link" ? t("Its shared link will stop working. The note goes from Pumice and all your devices too.", "Её открытая ссылка перестанет работать. Заметка исчезнет и из Pumice, и со всех ваших устройств.") : t("It goes from Pumice and all your devices too.", "Она исчезнет и из Pumice, и со всех ваших устройств."), ok: t("Delete", "Удалить"), danger: true }))) return;
    try { await api(doc(id), { method: "DELETE" }); docs = docs.filter((d) => d.id !== id); picture("trash"); toast(t("Deleted", "Удалено")); await back(); } catch (e) { failed(e); }
  };
  let queue = Promise.resolve();
  const tick = (line) => {
    queue = queue.then(async () => {
      const lines = n.body.split("\n");
      lines[line] = lines[line].replace(/\[([ xX])\]/, (_, m) => (m === " " ? "[x]" : "[ ]"));
      const body = lines.join("\n");
      try { n.print = (await api(doc(id), { method: "PUT", body: { content: await packed(n, body), print: n.print } })).print; n.body = body; relist(id, { at: new Date().toISOString() }); } catch (e) { failed(e.changed ? new Error(t("The note has changed elsewhere", "Заметка изменилась в другом месте")) : e); if (e.changed) return render(); }
      draw();
    });
  };
  const link = (to, said) => {
    const d = find(to);
    if (d) return el("a", { href: href({ doc: d.id }), "data-in": "" }, said);
    return el("button", { type: "button", class: "missing", onclick: async () => { if (await ask(t(`Create “${to}”?`, `Создать «${to}»?`), { ok: t("Create", "Создать") })) go(href({ new: "1", title: to.split("/").pop(), ...(holding(id)[0] && { book: holding(id)[0].id }) })); } }, said);
  };
  const draw = () => text.replaceChildren(isDrawing(id) ? empty(t("This is a drawing. It opens in Pumice.", "Это рисунок. Он открывается в Pumice.")) : n.body.trim() ? markdown(n.body, { link, tick }) : el("p", { class: "quiet" }, t("The note is empty", "Заметка пуста")));
  draw();
  const from = el("section", { class: "from", hidden: true });
  if (!n.sealed) api(`doc?links=${encodeURIComponent(id)}`).then(({ ids }) => { from.hidden = !ids.length; from.append(el("h2", {}, t("Linked from", "Ссылаются сюда")), ...ids.map((x) => docs.find((d) => d.id === x)).filter(Boolean).map((d) => el("a", { class: "line", href: href({ doc: d.id }), "data-in": "" }, icon("note", 18), el("span", {}, nameOf(d))))); }).catch(() => {});
  page.leave = () => queue;
  return [top(name, isDrawing(id) ? null : round(t("Edit", "Править"), "edit", () => go(href({ doc: id, edit: "1" }), { replace: true })), dots),
    el("article", { class: "column narrow" }, el("p", { class: "meta" }, icon(n.sealed ? "lock" : "note", 15), age(n.at), holding(id).map((b) => el("a", { href: href({ notebook: b.id }), "data-in": "" }, b.name)), n.mode === "public" || n.mode === "link" ? t("shared by link", "открыта по ссылке") : null), el("h1", { class: "title" }, name), text, from)];
}

/** The new name, or the next free one like it. */
async function rename(id, dir, title) {
  const ext = /\.md$/i.exec(id)?.[0] ?? "";
  for (let i = 0; i < 5; i++) {
    const to = freeID(dir, title, ext, id);
    if (to === id) return id;
    try { await api(doc(id), { method: "PATCH", body: { id: to } }); return to; } catch (e) {
      if (e.open) throw new Error(t("The note is shared by its name: it is renamed in Pumice", "Заметка открыта по ссылке с этим именем: переименовать её можно в Pumice"));
      if (!e.taken) throw e;
      docs.push({ id: to, at: "", mode: "", sealed: false });
    }
  }
  throw new Error(t("There is one already", "Такая уже есть"));
}

/** Writes a new note, or the one given. Whatever is typed is saved a moment later. */
function write(q, n = null) {
  const dir = n ? folderOf(n.id) : bookOf(q.get("book"))?.path ?? "", first = n ? titleOf(n.id) : q.get("title") ?? "";
  let was = isUntitled(first) ? "" : first, body = n?.body ?? "", timer, queue = Promise.resolve(), stopped = false;
  const mine = page, state = el("span", { class: "state", role: "status" });
  const title = el("textarea", { class: "name", rows: "1", value: was, placeholder: t("Title", "Название"), "aria-label": t("Title", "Название"), maxlength: 110, spellcheck: true });
  const dirty = () => ed.text !== body || title.value.trim() !== was;
  const later = () => { state.textContent = ""; clearTimeout(timer); timer = setTimeout(() => flush(false).catch(() => {}), 900); };

  async function step(all) {
    const text = ed.text, name = title.value.replace(/\s+/g, " ").trim();
    if (!n) {
      if (!text.trim() && !name) return;
      let made;
      for (let i = 0; !made; i++) {
        const id = freeID(dir, name);
        try { made = { id, ...(await api(doc(id), { method: "PUT", body: { content: text } })) }; } catch (e) { if (!e.taken || i > 4) throw e; docs.push({ id, at: "", mode: "", sealed: false }); }
      }
      n = { id: made.id, print: made.print, mode: "private_plain" };
      body = text; was = name;
      docs.unshift({ id: n.id, at: new Date().toISOString(), mode: n.mode, sealed: false, pinned: false, start: text.slice(0, 300) });
      if (page === mine) { history.replaceState(history.state, "", href({ doc: n.id, edit: "1" })); last = here(); }
      picture("pencil");
    } else if (text !== body) {
      try { n.print = (await api(doc(n.id), { method: "PUT", body: { content: await packed(n, text), print: n.print }, keepalive: text.length < 15000 })).print; } catch (e) {
        if (!e.changed && e.status !== 404) throw e;
        return clash(text, name, e.status === 404);
      }
      body = text;
      relist(n.id, { at: new Date().toISOString(), start: n.sealed ? undefined : text.slice(0, 300) });
    }
    if (all && name !== was) {
      const from = n.id, to = await rename(from, folderOf(from), name);
      was = name;
      relist(from, { id: to });
      const d = await open(to);
      // A note that links to itself has been changed by its new name.
      if (d.body !== body && ed.text === body) { ed.field.value = d.body; ed.field.dispatchEvent(new Event("input")); }
      n = { ...n, ...d };
      body = d.body;
      if (page === mine) { history.replaceState(history.state, "", href({ doc: to, edit: "1" })); last = here(); }
    }
  }
  /** Changed somewhere else in the meantime: both stay. */
  async function clash(text, name, gone) {
    if (n.sealed) throw new Error(t("Changed elsewhere. Copy your text and open the note again", "Изменена в другом месте. Скопируйте свой текст и откройте заметку заново"));
    await load();
    const id = freeID(folderOf(n.id), name || titleOf(n.id)), a = await api(doc(id), { method: "PUT", body: { content: text } });
    n = { id, print: a.print, mode: "private_plain" };
    body = text;
    was = isUntitled(titleOf(id)) ? "" : titleOf(id);
    title.value = was;
    docs.unshift({ id, at: new Date().toISOString(), mode: n.mode, sealed: false, pinned: false, start: text.slice(0, 300) });
    if (page === mine) { history.replaceState(history.state, "", href({ doc: id, edit: "1" })); last = here(); }
    toast(gone ? t("The note was deleted elsewhere. Yours is kept as a new one", "Заметку удалили в другом месте. Ваш текст сохранён новой заметкой") : t("The note changed elsewhere. Yours is kept beside it", "Заметка изменилась в другом месте. Ваш текст сохранён рядом"));
  }
  /** `all`: the name too; while it is typed it would be a new one every second. */
  function flush(all) {
    clearTimeout(timer);
    queue = queue.catch(() => {}).then(() => step(all)).then(() => { state.textContent = ""; }, (e) => {
      state.textContent = t("Not saved", "Не сохранено");
      state.title = e.message;
      if (!stopped) timer = setTimeout(() => flush(all).catch(() => {}), 8000);
      throw e;
    });
    return queue;
  }

  const file = el("input", { type: "file", accept: "image/*", multiple: true, hidden: true, onchange: () => { add([...file.files]); file.value = ""; } });
  async function add(files) {
    // Pictures lie beside the notes and are not encrypted.
    if (n?.sealed) return toast(t("Pictures cannot be added to an encrypted note", "В зашифрованную заметку картинку не добавить"));
    for (const f of files) try {
      state.textContent = t("Adding the picture…", "Добавляю картинку…");
      const { url } = await api("img", { method: "POST", body: { ...(await smaller(f)), doc: n?.id ?? "" } });
      ed.insert(`\n![](${url})\n`);
    } catch (e) { failed(e); } finally { state.textContent = ""; }
  }
  const ed = editor(body, { titles: () => docs.filter((d) => !d.sealed && !isUntitled(titleOf(d.id))).map((d) => titleOf(d.id)), pick: () => file.click(), paste: add, changed: later });
  const grow = () => { title.style.height = "auto"; title.style.height = `${title.scrollHeight}px`; };
  title.addEventListener("input", () => { if (/\n/.test(title.value)) title.value = title.value.replace(/\n+/g, " "); grow(); later(); });
  title.addEventListener("blur", () => flush(true).catch(failed));
  title.addEventListener("keydown", (e) => { if (e.key === "Enter" && !e.isComposing) { e.preventDefault(); ed.field.focus(); ed.field.setSelectionRange(0, 0); } });
  const done = async () => { if (!(await leave())) return; if (!n) return back(); page.leave = null; go(href({ doc: n.id }), { replace: true }); };
  mine.keys = true;
  mine.unsaved = dirty;
  mine.hide = () => { if (dirty()) flush(false).catch(() => {}); };
  mine.leave = async () => { if (dirty()) await flush(true); else await queue.catch(() => {}); stopped = true; clearTimeout(timer); };
  const head = top(was, state, button(t("Done", "Готово"), done, { kind: "ink" }));
  mine.ready = () => { grow(); (was || body ? ed.field : title).focus({ preventScroll: true }); if (n) ed.field.setSelectionRange(0, 0); };
  head.addEventListener("keydown", (e) => { if (e.key === "Escape") done(); });
  ed.field.addEventListener("keydown", (e) => { if (e.key === "Escape" && !e.defaultPrevented) done(); });
  return [head, el("div", { class: "column narrow writing" }, title, ed.root, file), ed.keys];
}
/** At most 2000 points, drawn anew: where it was taken does not go along. */
async function smaller(f) {
  let b;
  try { b = await createImageBitmap(f); } catch { throw new Error(t("This picture cannot be read", "Эту картинку не прочитать")); }
  const k = Math.min(1, 2000 / Math.max(b.width, b.height)), c = el("canvas"), g = c.getContext("2d");
  c.width = Math.max(1, Math.round(b.width * k)); c.height = Math.max(1, Math.round(b.height * k));
  g.fillStyle = "#fff"; g.fillRect(0, 0, c.width, c.height); g.drawImage(b, 0, 0, c.width, c.height);
  return { mime: "image/jpeg", data: c.toDataURL("image/jpeg", 0.85).split(",")[1] };
}

// MARK: Who it is

async function passkey() {
  const o = await api("auth?action=login-options", { method: "POST" });
  const a = await navigator.credentials.get({ publicKey: { ...o, challenge: b64urlToBuf(o.challenge), allowCredentials: o.allowCredentials.map((c) => ({ ...c, id: b64urlToBuf(c.id) })), extensions: { prf: { eval: { first: PRF_SALT } } } } });
  const { wrappedKey } = await api("auth?action=login-verify", { method: "POST", body: { id: a.id, authenticatorData: bufToB64url(a.response.authenticatorData), clientDataJSON: bufToB64url(a.response.clientDataJSON), signature: bufToB64url(a.response.signature) } });
  const secret = a.getClientExtensionResults().prf?.results?.first;
  if (secret && wrappedKey) { vault = await unwrapMasterKey(wrappedKey, await deriveKekFromPrf(secret)); await cacheDeviceVaultKey(vault); }
}
async function unlock() {
  await passkey();
  if (!vault) throw new Error(t("This Passkey does not hold the key to the encrypted notes", "В этом Passkey нет ключа к зашифрованным заметкам"));
}
async function addPasskey() {
  const o = await api("auth?action=register-options", { method: "POST" }), options = { ...o, challenge: b64urlToBuf(o.challenge), user: { ...o.user, id: b64urlToBuf(o.user.id) }, extensions: { prf: { eval: { first: PRF_SALT } } } };
  const c = await navigator.credentials.create({ publicKey: options }), spki = c.response.getPublicKey?.(), secret = c.getClientExtensionResults().prf?.results?.first;
  if (!spki) throw new Error(t("The browser gives no key", "Браузер не отдал ключ"));
  // Only the key that already opens the notes goes in: a second one would open nothing.
  const wrappedKey = secret && vault ? await wrapMasterKey(vault, await deriveKekFromPrf(secret)) : null;
  await api("auth?action=register-verify", { method: "POST", body: { id: c.id, clientDataJSON: bufToB64url(c.response.clientDataJSON), publicKeySpki: bufToB64url(spki), wrappedKey } });
  toast(t("The Passkey is added", "Passkey добавлен"));
}
async function signOut() {
  if (!(await ask(t("Sign out?", "Выйти?"), { ok: t("Sign out", "Выйти") }))) return;
  await api("auth?action=logout", { method: "POST" });
  await clearDeviceVaultKey();
  location.href = "/";
}

function door() {
  const enter = async () => { history.replaceState(history.state, "", here()); await start(); };
  const field = el("input", { type: "password", autocomplete: "current-password", placeholder: t("Key", "Ключ"), "aria-label": t("Key", "Ключ"), required: true });
  main.replaceChildren(el("div", { class: "door" }, drawing(HEAD, 112), el("h1", { class: "title" }, "Murmeow"),
    account.passkey && window.PublicKeyCredential ? button(t("Sign in with a Passkey", "Войти с Passkey"), doing(async () => { await passkey(); await enter(); }), { symbol: "key", kind: "ink" }) : null,
    account.key ? el("form", { onsubmit: async (e) => { e.preventDefault(); try { await api("auth?action=key", { method: "POST", body: { key: field.value } }); await enter(); } catch { toast(t("Wrong key", "Ключ не подошёл")); } } }, field, el("button", { class: "bordered" }, t("Sign in with the key", "Войти по ключу"))) : null,
    !account.key && !account.passkey ? el("p", { class: "quiet" }, t("Set MURMEOW_KEY on the server to sign in.", "Чтобы войти, задайте на сервере MURMEOW_KEY.")) : null));
  bar.hidden = true;
}

/** Somebody's link: one note to read, nothing else. */
async function guest(id, h) {
  try {
    const d = await api(`${doc(id)}&h=${encodeURIComponent(h)}`), body = isEncryptedContent(d.content) ? (await decryptEnvelope(d.content, null)).plaintext : d.content, name = nameOf({ id, start: body });
    document.title = `${name} – Murmeow`;
    main.replaceChildren(el("article", { class: "column narrow guest" }, el("h1", { class: "title" }, name), isDrawing(id) ? empty(t("This is a drawing and cannot be shown here", "Это рисунок, здесь его не показать")) : markdown(body, { picture: (p) => `${p}&doc=${encodeURIComponent(id)}&h=${encodeURIComponent(h)}` })));
  } catch (e) { main.replaceChildren(empty(e.status ? t("The link does not work", "Ссылка не работает") : t("The link has lost its key", "В ссылке не хватает ключа"))); }
  bar.hidden = true;
}

async function start() {
  const q = new URLSearchParams(location.search);
  if (q.get("h")) return guest(q.get("doc") ?? q.get("id"), q.get("h"));
  try {
    account = await api("auth");
    if (!account.signedIn) return door();
    vault ??= (await restoreDeviceVaultKey())?.key ?? null;
    await load();
    await render();
  } catch (e) { bar.hidden = true; main.replaceChildren(empty(e.message, button(t("Try again", "Ещё раз"), start))); }
}

// The keys stay above the keyboard of a phone.
const lift = () => { const v = window.visualViewport; if (v) document.documentElement.style.setProperty("--keyboard", `${Math.max(0, innerHeight - v.height - v.offsetTop)}px`); };
window.visualViewport?.addEventListener("resize", lift);
window.visualViewport?.addEventListener("scroll", lift);
history.scrollRestoration = "manual";
document.body.append(main, bar, live);
start();
