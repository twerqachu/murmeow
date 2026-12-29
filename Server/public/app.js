import { el, locale, t } from "./dom.js";
import { markdown } from "./markdown.js";

async function api(method, path, body) {
  let r;
  try {
    r = await fetch(`/api/${path}`, { method, headers: { "X-Murmeow": "1", ...(body ? { "Content-Type": "application/json" } : {}) }, body: body && JSON.stringify(body) });
  } catch { throw new Error(t("No connection to the server", "Нет связи с сервером")); }
  const v = await r.json().catch(() => ({}));
  if (r.status === 401 && path !== "login") { gate(); throw Object.assign(new Error("401"), { silent: true }); }
  if (!r.ok) throw Object.assign(new Error(v.error || `${r.status}`), { status: r.status });
  return v;
}

let toastTimer;
function toast(text) {
  document.querySelector(".toast")?.remove();
  const e = el("div", { class: "toast", role: "status" }, text);
  document.body.append(e);
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => e.remove(), 4000);
}
const attempt = async (work) => { try { return await work(); } catch (e) { if (!e.silent) toast(e.message); } };

const clock = (s) => {
  s = Math.max(0, Math.floor(s || 0));
  const m = Math.floor(s / 60) % 60, h = Math.floor(s / 3600), z = String(s % 60).padStart(2, "0");
  return h ? `${h}:${String(m).padStart(2, "0")}:${z}` : `${m}:${z}`;
};
const when = (d, o = { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" }) => new Intl.DateTimeFormat(locale, o).format(new Date(d));
const day = (d) => when(d, { day: "numeric", month: "long", year: "numeric" });

const state = { tab: "recordings", query: "", recordings: [], shelves: { notebooks: [], reminders: [] }, notes: { locked: 0, notes: [] }, revision: -1, open: null, signed: false };
let ui, asked = 0;

function gate() {
  state.signed = false;
  state.revision = -1;
  const key = el("input", { type: "password", autocomplete: "current-password", required: true, placeholder: t("Key", "Ключ"), "aria-label": t("Key", "Ключ") });
  const trouble = el("p", { class: "quiet", role: "alert" });
  document.body.replaceChildren(el("main", { class: "gate" }, el("form", {
    onsubmit: async (e) => {
      e.preventDefault();
      trouble.textContent = "";
      try { await api("POST", "login", { key: key.value.trim() }); await start(); } catch (x) {
        trouble.textContent = x.status === 401 ? t("This is not the key", "Ключ не подошёл") : x.message;
      }
    },
  }, el("img", { src: "/icon.svg", alt: "" }), el("h1", {}, "Murmeow"), el("p", { class: "quiet" }, t("Enter the key you gave the server.", "Введите ключ, который вы задали серверу.")),
    key, el("button", { class: "pill" }, t("Open", "Открыть")), trouble)));
  key.focus();
}

function frame() {
  const tab = (id, name) => el("button", { class: "pill", "data-tab": id, onclick: () => { state.tab = id; list(); } }, name);
  let typing;
  const search = el("input", {
    type: "search", placeholder: t("Search", "Поиск"), "aria-label": t("Search", "Поиск"),
    oninput: () => { clearTimeout(typing); typing = setTimeout(() => { state.query = search.value; if (state.tab !== "notes") state.tab = "recordings"; attempt(load); }, 200); },
  });
  ui = {
    list: el("div", { class: "list" }), page: el("main", { class: "page" }),
    app: el("div", { class: "app" }),
  };
  ui.app.append(el("nav", { class: "side" }, el("div", { class: "top" },
    el("div", { class: "brand" }, el("img", { src: "/icon.svg", alt: "" }), "Murmeow",
      el("button", { class: "quiet", onclick: () => { location.hash = "access"; } }, t("Access", "Доступ")),
      el("button", { class: "quiet", onclick: () => attempt(async () => { await api("POST", "logout"); gate(); }) }, t("Sign out", "Выйти"))),
    search, el("div", { class: "tabs" }, tab("recordings", t("Recordings", "Записи")), tab("notebooks", t("Notebooks", "Блокноты")), tab("reminders", t("Reminders", "Напоминания")), tab("notes", t("Notes", "Заметки")))), ui.list), ui.page);
  document.body.replaceChildren(ui.app);
}

/** Only the answer to the last question counts. */
async function load() {
  const n = ++asked;
  const [r, s, notes] = await Promise.all([api("GET", `recordings?q=${encodeURIComponent(state.query)}`), api("GET", "shelves"), api("GET", "notes")]);
  if (n !== asked) return;
  Object.assign(state, { recordings: r.recordings, revision: r.revision, shelves: s, notes });
  list();
}

const row = (r) => el("button", { class: "row", "data-id": r.id, "aria-current": String(state.open?.id === r.id), onclick: () => { location.hash = r.id; } },
  el("b", {}, (r.favorite ? "★ " : "") + r.title), el("span", { class: "quiet" }, `${when(r.created_at)}${r.duration ? ` · ${clock(r.duration)}` : ""}`),
  r.tldr && el("span", { class: "quiet two" }, r.tldr));

function list() {
  for (const b of ui.app.querySelectorAll("[data-tab]")) b.setAttribute("aria-current", b.dataset.tab === state.tab ? "page" : "false");
  const empty = (text) => el("p", { class: "empty" }, text), out = [];
  if (state.tab === "recordings") {
    let last;
    for (const r of state.recordings) {
      const d = when(r.created_at, { month: "long", year: "numeric" });
      if (d !== last) out.push(el("div", { class: "group" }, (last = d)));
      out.push(row(r));
    }
    if (!out.length) out.push(empty(state.query ? t("Nothing found", "Ничего не нашлось") : t("Nothing here yet. In Murmeow open Settings → Storage and connect this server.", "Пока пусто. В Murmeow откройте «Настройки» → «Хранение» и подключите этот сервер.")));
  } else if (state.tab === "notebooks") {
    for (const n of state.shelves.notebooks.toSorted((a, b) => a.name.localeCompare(b.name))) {
      out.push(el("button", { class: "row", onclick: () => { location.hash = `book-${n.id}`; } }, el("b", {}, n.name), el("span", { class: "quiet" }, [t(`Recordings: ${n.entries.length}`, `Записей: ${n.entries.length}`), n.notes.length && t(`notes: ${n.notes.length}`, `заметок: ${n.notes.length}`)].filter(Boolean).join(" · "))));
    }
    if (!out.length) out.push(empty(t("No notebooks", "Блокнотов нет")));
  } else if (state.tab === "notes") {
    const words = state.query.toLowerCase().split(/\s+/).filter(Boolean);
    for (const n of state.notes.notes.toSorted((a, b) => b.pinned - a.pinned || b.modified.localeCompare(a.modified))) {
      const all = `${n.title}\n${n.body}\n${shelvesOf(n).join("\n")}`.toLowerCase();
      if (words.every((w) => all.includes(w))) out.push(noteRow(n));
    }
    if (!out.length) out.push(empty(state.query ? t("Nothing found", "Ничего не нашлось") : t("No notes", "Заметок нет")));
    if (state.notes.locked) out.push(empty(t(`Locked notes: ${state.notes.locked}. They open only in Murmeow, the server cannot read them.`, `Закрытых заметок: ${state.notes.locked}. Они открываются только в Murmeow, сервер прочитать их не может.`)));
  } else {
    for (const r of state.shelves.reminders.toSorted((a, b) => a.done - b.done || a.at.localeCompare(b.at))) {
      out.push(el("button", { class: "row", onclick: () => { location.hash = r.recording; } }, el("b", {}, (r.done ? "✓ " : "") + r.text), el("span", { class: "quiet" }, [when(r.at), r.who].filter(Boolean).join(" · "))));
    }
    if (!out.length) out.push(empty(t("No reminders", "Напоминаний нет")));
  }
  const top = ui.list.scrollTop;
  ui.list.replaceChildren(...out);
  ui.list.scrollTop = top;
}

const shelvesOf = (n) => state.shelves.notebooks.filter((b) => b.notes.some((x) => String(x.note ?? x).toLowerCase() === n.id)).map((b) => b.name);
const noteRow = (n) => el("button", { class: "row", onclick: () => { location.hash = `note-${n.id}`; } }, el("b", {}, (n.pinned ? "★ " : "") + (n.title || t("Untitled", "Без названия"))), el("span", { class: "quiet" }, [when(n.modified), ...shelvesOf(n)].join(" · ")));

const back = () => el("button", { class: "pill back", onclick: () => { location.hash = ""; } }, t("← Back", "← Назад"));

async function route() {
  const h = location.hash.slice(1);
  ui.app.classList.toggle("reading", !!h);
  if (h.startsWith("book-")) return book(h.slice(5));
  if (h.startsWith("note-")) return note(h.slice(5));
  if (h === "access") return attempt(access);
  if (!h) { state.open = null; ui.page.replaceChildren(el("p", { class: "empty" }, t("Choose a recording", "Выберите запись"))); return list(); }
  try {
    const r = await api("GET", `recording?id=${encodeURIComponent(h)}`);
    if (location.hash.slice(1) === h) recording(r);
  } catch (e) {
    if (e.silent || location.hash.slice(1) !== h) return;
    state.open = null;
    ui.page.replaceChildren(el("div", { class: "sheet" }, back(), el("p", { class: "empty" }, e.status === 404 ? t("This recording is not here", "Такой записи здесь нет") : e.message)));
  }
}

function note(id) {
  state.open = null;
  const n = state.notes.notes.find((x) => x.id === id);
  if (!n) { location.hash = ""; return; }
  const find = (name) => state.notes.notes.find((x) => x.title.trim().toLowerCase() === name.toLowerCase());
  ui.page.replaceChildren(el("article", { class: "sheet" }, back(), shelvesOf(n).length ? el("p", { class: "quiet" }, shelvesOf(n).join(" · ")) : null, el("h1", {}, n.title || t("Untitled", "Без названия")),
    el("p", { class: "quiet" }, when(n.modified, { dateStyle: "long", timeStyle: "short" })),
    markdown(n.body, { picture: (p) => `/api/picture?id=${p}`, link: (name) => { const to = find(name); return to && `#note-${to.id}`; } })));
  scrollTo(0, 0);
  list();
}

/** Who may ask the server, and what is open to others. */
async function access() {
  state.open = null;
  const [tokens, shares] = await Promise.all([api("GET", "tokens"), api("GET", "shares")]);
  if (location.hash !== "#access") return;
  const drop = (path, question) => () => confirm(question) && attempt(async () => { await api("DELETE", path); await access(); });
  const name = el("input", { type: "text", required: true, maxLength: 100, placeholder: t("What it is for", "Для чего"), "aria-label": t("Name", "Название") });
  const read = el("input", { type: "checkbox", checked: true }), made = el("div", { role: "status" });
  const form = el("form", {
    class: "tools", onsubmit: (e) => {
      e.preventDefault();
      attempt(async () => {
        const { token } = await api("POST", "token", { name: name.value, rights: read.checked ? "read" : "full" });
        await access();
        document.querySelector(".made").replaceChildren(el("p", {}, t("Copy it now: it will not be shown again.", "Скопируйте сейчас: больше он не покажется.")), el("code", {}, token));
      });
    },
  }, name, el("label", { class: "check" }, read, el("span", {}, t("Read only", "Только чтение"))), el("button", { class: "pill" }, t("New token", "Новый токен")));
  made.className = "made";
  const line = (title, about, button) => el("li", { class: "line" }, el("div", {}, el("b", {}, title), el("span", { class: "quiet" }, about)), button);
  ui.page.replaceChildren(el("article", { class: "sheet" }, back(), el("h1", {}, t("Access", "Доступ")),
    el("p", { class: "quiet" }, t("Nothing here opens without the key or a token, except the links below.", "Без ключа или токена здесь не открывается ничего, кроме ссылок ниже.")),
    el("h2", {}, t("Devices and tokens", "Устройства и токены")),
    el("ul", {}, tokens.map((k) => line(k.name, [k.rights === "read" ? t("read only", "только чтение") : t("full access", "полный доступ"), k.used ? t(`last seen ${when(k.used)}`, `был ${when(k.used)}`) : t("not used yet", "ещё не использован")].join(" · "),
      el("button", { class: "pill", onclick: drop(`token?id=${k.id}`, t(`Revoke “${k.name}”?`, `Отозвать «${k.name}»?`)) }, t("Revoke", "Отозвать"))))),
    form, made,
    el("h2", {}, t("Open links", "Открытые ссылки")),
    shares.length ? el("ul", {}, shares.map((s) => line(t(`Made ${when(s.created)}`, `Создана ${when(s.created)}`), [s.most ? t(`opened ${s.views} of ${s.most}`, `открыта ${s.views} из ${s.most}`) : t(`opened: ${s.views}`, `открыта раз: ${s.views}`), s.expires && t(`until ${when(s.expires)}`, `до ${when(s.expires)}`), s.password && t("password", "с паролем")].filter(Boolean).join(" · "),
      el("button", { class: "pill", onclick: drop(`share?id=${s.id}`, t("Close this link?", "Закрыть ссылку?")) }, t("Close", "Закрыть"))))) : el("p", { class: "quiet" }, t("None. A note is opened to others in Murmeow, in the menu of the note.", "Нет. Открыть заметку другим можно в Murmeow, в меню заметки."))));
  list();
}

function book(id) {
  state.open = null;
  const n = state.shelves.notebooks.find((x) => x.id === id);
  if (!n) { location.hash = ""; return; }
  const known = new Map(state.recordings.map((r) => [r.id, r]));
  // Locked ones are not among the notes the page gets.
  const notes = state.notes.notes.filter((x) => n.notes.includes(x.id));
  const chapters = n.entries.filter((e) => e.chapter).sort((a, b) => (a.chapter.year ?? Infinity) - (b.chapter.year ?? Infinity) || 0);
  ui.page.replaceChildren(el("div", { class: "sheet" }, back(), el("h1", {}, n.name),
    chapters.map((e) => [e.chapter.time && el("h2", {}, e.chapter.time), el("p", { class: "chapter" }, e.chapter.text)]),
    notes.length > 0 && [el("h2", {}, t("Notes", "Заметки")), notes.map(noteRow)],
    el("h2", {}, t("Recordings", "Записи")), n.entries.map((e) => known.get(e.recording)).filter(Boolean).map(row)));
  list();
}

function recording(r) {
  const a = r.analysis, same = state.open?.id === r.id, old = same ? ui.page.querySelector("audio") : null;
  state.open = r;
  const save = (c) => attempt(async () => { recording({ ...(await api("PATCH", `recording?id=${r.id}`, c)), audio: r.audio, picture: r.picture }); await load(); });

  const title = el("h1", { contenteditable: "plaintext-only", spellcheck: "false", role: "textbox", "aria-label": t("Title", "Название") }, r.title);
  title.addEventListener("keydown", (e) => {
    if (e.key === "Enter") { e.preventDefault(); title.blur(); }
    if (e.key === "Escape") { title.textContent = r.title; title.blur(); }
  });
  title.addEventListener("blur", () => {
    const v = title.textContent.trim();
    if (!v) title.textContent = r.title; else if (v !== r.title) save({ title: v });
  });

  // The same player goes on when the page is drawn again.
  const audio = r.audio ? old ?? el("audio", { controls: true, preload: "metadata", src: `/api/file?id=${r.id}&kind=audio` }) : null;
  const jump = (s) => { audio.currentTime = s; audio.play(); };
  const stamp = (s) => (audio && s != null ? el("button", { onclick: () => jump(s), "aria-label": t(`Play from ${clock(s)}`, `Слушать с ${clock(s)}`) }, clock(s)) : el("time", {}, s == null ? "" : clock(s)));

  const state_ = (kind, text) => r.states[`${kind}:${text.trim().toLowerCase()}`] ?? {};
  const task = (kind, key, text) => el("li", {}, el("label", { class: "task" },
    el("input", { type: "checkbox", checked: !!state_(kind, key).done, onchange: (e) => save({ done: { kind, text: key, value: e.target.checked } }) }), el("span", {}, text)));
  const part = (name, items, cls) => (items?.length ? [el("h2", {}, name), el("ul", { class: cls }, items)] : []);
  const owed = (p) => `${p.mine ? t("I", "Я") : p.person || "?"} → ${p.mine ? p.person || "?" : t("me", "мне")}: ${p.text}${p.due ? ` (${t("by", "до")} ${day(p.due)})` : ""}`;
  const views = { psychologist: t("Psychologist", "Психолог"), doctor: t("Doctor", "Доктор"), interlocutor: t("Companion", "Собеседник") };

  const segments = r.transcript?.segments ?? [], voices = new Set(segments.map((s) => s.speaker).filter(Boolean)).size > 1;
  const said = segments.map((s) => el("div", { class: "said" }, stamp(s.start), el("p", {}, voices && s.speaker ? el("b", {}, `${s.speaker}: `) : null, s.text.trim())));
  if (audio) {
    let now = -1;
    audio.ontimeupdate = () => {
      const i = segments.findLastIndex((s) => s.start <= audio.currentTime);
      if (i === now) return;
      said[now]?.classList.remove("now");
      said[(now = i)]?.classList.add("now");
    };
  }

  const top = ui.page.scrollTop;
  ui.page.replaceChildren(el("article", { class: "sheet" }, back(), title,
    el("p", { class: "quiet" }, [when(r.createdAt, { dateStyle: "long", timeStyle: "short" }), r.duration ? clock(r.duration) : ""].filter(Boolean).join(" · ")),
    el("div", { class: "tools" },
      el("button", { class: "pill", "aria-pressed": String(r.favorite), onclick: () => save({ favorite: !r.favorite }) }, t("Favorite", "Избранное")),
      segments.length ? el("button", { class: "pill", onclick: () => attempt(async () => { await navigator.clipboard.writeText(segments.map((s) => (voices && s.speaker ? `${s.speaker}: ` : "") + s.text.trim()).join("\n")); toast(t("Copied", "Скопировано")); }) }, t("Copy text", "Скопировать текст")) : null,
      r.audio ? el("button", { class: "pill", onclick: () => { el("a", { href: `/api/file?id=${r.id}&kind=audio&name=${encodeURIComponent(`${r.title}.m4a`)}`, download: `${r.title}.m4a` }).click(); } }, t("Download sound", "Скачать звук")) : null,
      el("button", {
        class: "pill", onclick: () => {
          if (!confirm(t("Delete this recording here and on all your devices?", "Удалить запись здесь и на всех ваших устройствах?"))) return;
          attempt(async () => { await api("DELETE", `recording?id=${r.id}`); location.hash = ""; await load(); });
        },
      }, t("Delete", "Удалить"))),
    audio, r.picture ? el("img", { class: "picture", src: `/api/file?id=${r.id}&kind=picture`, alt: "" }) : null,
    a?.tldr ? [el("h2", {}, t("In short", "Коротко")), el("p", {}, a.tldr)] : null,
    part(t("Main points", "Главное"), a?.summary?.map((s) => el("li", {}, s)), "dots"),
    part(t("Tasks", "Задачи"), a?.actionItems?.map((s) => task("action", s, s))),
    part(t("Promises", "Обещания"), r.promises.filter((p) => state_("promise", p.id).rating !== -1).map((p) => task("promise", p.id, owed(p)))),
    part(t("To come back to", "Вернуться к этому"), a?.followUpsStore?.map((s) => task("follow_up", s, s))),
    a?.keyMoments?.length ? [el("h2", {}, t("Moments", "Моменты")), a.keyMoments.map((m) => el("div", { class: "said" }, stamp(m.time), el("p", {}, m.text)))] : null,
    a?.perspectives?.map((p) => [el("h2", {}, views[p.kind] ?? p.kind), el("p", {}, p.text)]),
    a?.tags?.length ? [el("h2", {}, t("Tags", "Теги")), el("div", { class: "tags" }, a.tags.map((x) => el("span", {}, x)))] : null,
    said.length ? [el("h2", {}, t("Transcript", "Расшифровка")), said] : null));
  ui.page.scrollTop = same ? top : 0;
  if (!same) scrollTo(0, 0);
  list();
}

/** What the phone has sent meanwhile appears by itself. */
async function look() {
  if (!state.signed || document.hidden) return;
  try {
    const { revision } = await api("GET", "revision");
    if (revision === state.revision) return;
    await load();
    const busy = document.activeElement?.isContentEditable;
    if (!busy && location.hash) await route();
  } catch { /* the next look tells */ }
}

async function start() {
  const r = await api("GET", "revision");
  state.signed = true;
  state.revision = r.revision;
  frame();
  await load();
  await route();
}

addEventListener("hashchange", () => { if (state.signed) route(); });
document.addEventListener("visibilitychange", look);
setInterval(look, 20000);
start().catch((e) => { if (!e.silent) { gate(); toast(e.message); } });
