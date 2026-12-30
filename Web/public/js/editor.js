import { el, icon, t } from "./dom.js";
import { markdown } from "./markdown.js";
import { Decoration, EditorSelection, EditorState, EditorView, Prec, StateEffect, StateField, WidgetType, defaultKeymap, history, historyKeymap, isolateHistory, keymap, placeholder, undo } from "./vendor/codemirror.js";
import { blocks as linesOf, erased, hiddenLead, indented, marked, pasted, put, returned, settled, typed, wrapped } from "./writing.js";

// The text is Markdown all the time; it only looks as it will be read. The marks come up around the cursor and nowhere else.

class Drawn extends WidgetType {
  constructor(key, make) { super(); this.key = key; this.make = make; }
  eq(o) { return o.key === this.key; }
  toDOM(view) { return this.make(view); }
  ignoreEvent() { return true; }
}
const HIDDEN = Decoration.replace({}), LONG = 200000;
const dot = (depth) => new Drawn(`dot${depth % 2}`, () => el("span", { class: `m-dot${depth % 2 ? " m-ring" : ""}`, "aria-hidden": "true" }));
const box = (done) => new Drawn(`box${done}`, (view) => {
  const e = el("input", { type: "checkbox", checked: done, tabindex: "-1", "aria-label": t("Done", "Сделано") });
  const s = el("span", { class: "m-box" }, e);
  // Without the cursor going there, and without the keyboard coming up.
  s.addEventListener("mousedown", (x) => x.preventDefault());
  e.addEventListener("click", (x) => {
    x.preventDefault();
    const l = view.state.doc.lineAt(view.posAtDOM(s)), m = /\[([ xX])\]/.exec(l.text);
    if (m) view.dispatch({ changes: { from: l.from + m.index + 1, to: l.from + m.index + 2, insert: m[1] === " " ? "x" : " " }, userEvent: "input" });
  });
  return s;
});
const picture = (src) => new Drawn(src, (view) => el("img", { class: "picture", src, alt: "", onload: () => view.requestMeasure() }));
const table = (text) => new Drawn(text, (view) => {
  const e = el("div", { class: "note m-table" }, markdown(text));
  e.addEventListener("mousedown", (x) => { x.preventDefault(); 
    // Into the cell that was clicked, at its end. The second line of the text is no row.
    const cell = x.target.closest("td, th"), row = cell?.parentNode, at = view.posAtDOM(e), n = row ? [...e.querySelectorAll("tr")].indexOf(row) : 0;
    const l = view.state.doc.line(Math.min(view.state.doc.lines, view.state.doc.lineAt(at).number + (n ? n + 1 : 0)));
    let p = 0;
    for (let c = cell?.cellIndex ?? 0; c >= 0; c--) p = l.text.indexOf("|", p + 1);
    view.focus();
    view.dispatch({ selection: { anchor: l.from + (p < 0 ? l.length : l.text.slice(0, p).trimEnd().length) } });
  });
  return e;
});

const focused = StateEffect.define();
/** What is drawn, and among it the leads of the lines, over which the cursor steps as over one sign. */
function drawn(state, hasFocus) {
  const all = [], leads = [], whole = [], text = state.doc.length > LONG ? "" : state.doc.toString(), { from: a, to: b, empty } = state.selection.main;
  const mark = (x, y, name) => { if (y > x) all.push(Decoration.mark({ class: name }).range(x, y)); };
  const hide = (x, y) => { if (y > x) all.push(HIDDEN.range(x, y)); };
  // A line may break at whatever is replaced: a comma must not be parted from the link before it.
  const joined = (x, y) => { while (x > 0 && !/\s/.test(text[x - 1])) x--; while (y < text.length && !/\s/.test(text[y])) y++; whole.push(Decoration.mark({ class: "m-whole" }).range(x, y)); };
  const line = (at, name) => all.push(Decoration.line({ class: name }).range(at));
  if (!text) return { all: Decoration.none, leads: Decoration.none, whole: Decoration.none };
  const lines = linesOf(text), here = (x, y) => hasFocus && a <= y && b >= x;
  const ends = new Map();
  for (const l of lines) if (l.kind === "code") ends.set(l.first, l.to);
  for (const l of lines) {
    const { from, to } = l;
    if (l.kind === "front") { line(from, "l-front"); continue; }
    if (l.kind === "code") {
      const last = ends.get(l.first) === to;
      line(from, `l-code${from === l.first ? " l-first" : ""}${last ? " l-last" : ""}${l.edge ? " l-fence" : ""}`);
      if (l.edge && !here(l.first, ends.get(l.first))) hide(from, l.edge === "first" ? from + l.marks : to);
      continue;
    }
    if (l.kind === "table") {
      if (here(from, to)) for (let p = from; p <= to; p = state.doc.lineAt(p).to + 1) line(p, "l-table"); else all.push(Decoration.replace({ widget: table(l.text), block: true }).range(from, to));
      continue;
    }
    if (l.kind === "rule") { line(from, here(from, to) ? "l-rule s-faint" : "l-rule l-drawn"); continue; }
    if (l.kind === "picture") {
      // Only what lies beside the notes; nothing is fetched from elsewhere.
      if (/^\/api\/img\?id=[^)\s&]+$/.test(l.address)) all.push(Decoration.replace({ widget: picture(l.address) }).range(from, to)); else mark(from, to, "s-faint");
      continue;
    }
    const names = [], lead = from + l.lead;
    if (l.level) {
      names.push(`l-h${Math.min(3, l.level)}`);
      if (here(from, to)) mark(from, lead, `m-hash m-${l.level}`); else hide(from, lead);
    }
    if (l.bars) names.push(`l-quote l-q${Math.min(3, l.bars)}`);
    if (l.item) names.push(`l-item l-i${l.item.depth}`);
    if (names.length) line(from, names.join(" "));
    if (l.item?.number) {
      if (l.quote) { hide(from, from + l.quote); leads.push(HIDDEN.range(from, from + l.quote)); }
      hide(from + l.quote, from + l.item.at);
      if (l.item.done === null) mark(from + l.item.at, lead, "m-number");
      else { const x = lead - 4; mark(from + l.item.at, x, "m-number"); all.push(Decoration.replace({ widget: box(l.item.done) }).range(x, lead)); }
    } else if (l.lead && !l.level) {
      const d = l.item ? Decoration.replace({ widget: l.item.done === null ? dot(l.item.depth) : box(l.item.done) }) : HIDDEN;
      all.push(d.range(from, lead));
      leads.push(HIDDEN.range(from, lead));
    }
    if (l.item?.done) mark(lead, to, "s-gone");
    let rest = lead;
    const call = l.bars && /^\[!(\w+)\][+-]?(?:[ \t]+|$)/.exec(text.slice(lead, to));
    if (call) {
      rest = lead + call[0].length;
      mark(lead, rest, "m-call");
      mark(rest, to, "s-strong s-ink");
      if (!(empty && here(lead, rest - 1))) { hide(lead, lead + 2); hide(lead + 2 + call[1].length, lead + 3 + call[1].length); }
    }
    for (const m of l.inside) {
      if (m.a < rest) continue;
      const isLink = m.kind === "link" || m.kind === "wiki", shown = empty && hasFocus && (isLink ? a > m.a && a < m.b : a >= m.a && a <= m.b);
      mark(m.x, m.y, `s-${isLink || m.kind === "address" ? "link" : m.kind}`);
      if (m.kind === "address") continue;
      if (shown) { mark(m.a, m.x, "s-faint"); mark(m.y, m.b, "s-faint"); continue; }
      let x = m.x;
      // Of "Folder/Note|its name" only the name.
      if (m.kind === "wiki") { const s = text.slice(m.x, m.y), cut = (s.indexOf("|") + 1) || (s.lastIndexOf("/") + 1); if (cut < s.length) x += cut; }
      hide(m.a, x);
      hide(m.y, m.b);
      if (m.kind !== "code" || m.y - m.x < 40) for (const p of [x, m.y]) joined(p, p);
    }
  }
  return { all: Decoration.set(all, true), leads: Decoration.set(leads, true), whole: Decoration.set(whole, true) };
}
const looks = StateField.define({
  create: (state) => ({ focus: false, ...drawn(state, false) }),
  update(was, tr) {
    let { focus } = was;
    for (const e of tr.effects) if (e.is(focused)) focus = e.value;
    return tr.docChanged || tr.selection || focus !== was.focus ? { focus, ...drawn(tr.state, focus) } : was;
  },
  provide: (f) => [EditorView.decorations.from(f, (v) => v.all), Prec.lowest(EditorView.decorations.from(f, (v) => v.whole)), EditorView.atomicRanges.of((v) => v.state.field(f).leads)],
});
/** A cursor among hidden marks goes to where it can be seen. */
const settle = EditorState.transactionFilter.of((tr) => {
  if (!tr.selection || tr.docChanged || !tr.newSelection.main.empty) return tr;
  const at = tr.newSelection.main.head, l = tr.newDoc.lineAt(at), kind = hiddenLead(l.text) && linesOf(tr.newDoc.toString()).find((x) => x.from <= at && x.to >= at)?.kind;
  if (kind !== "text") return tr;
  const old = tr.startState.selection.main, to = settled(l.text, l.from, at, old.empty ? old.head : -1);
  return to === at ? tr : [tr, { selection: EditorSelection.cursor(to), sequential: true }];
});

/** `titles` for the links, `pick` opens the choice of a picture, `changed` is told of every change. */
export function editor(body, { titles, pick, paste, changed }) {
  const offers = el("div", { class: "menu offers", role: "listbox", hidden: true });
  const root = el("div", { class: "write look" });
  let choices = [], at = 0, asked = 0, dismissed = false;

  const now = (v = view) => { const { from, to } = v.state.selection.main; return { s: v.state.doc.toString(), a: from, b: to }; };
  /** Only what differs is replaced, in one step for undo. Whether there was anything to do. */
  function apply(e, v = view) {
    if (!e) return false;
    const old = v.state.doc.toString(), { s } = e;
    let x = 0, y = 0;
    while (x < old.length && x < s.length && old[x] === s[x]) x++;
    while (y < old.length - x && y < s.length - x && old[old.length - 1 - y] === s[s.length - 1 - y]) y++;
    v.dispatch({ changes: { from: x, to: old.length - y, insert: s.slice(x, s.length - y) }, selection: EditorSelection.range(e.a, e.b), scrollIntoView: true, userEvent: "input", annotations: isolateHistory.of("full") });
    return true;
  }
  const run = (change) => () => { apply(change(now())); view.focus(); };
  const isCode = (v) => { const p = v.state.selection.main.head; return linesOf(v.state.doc.toString()).some((l) => l.kind === "code" && l.from <= p && l.to >= p); };
  const key = (change) => (v) => !isCode(v) && apply(change(now(v)), v);
  const wrap = (mark) => (e) => wrapped(e, mark), inserted = (text, back = 0) => (e) => put(e, e.a, e.b, text, back);
  const today = () => { const d = new Date(); return [d.getFullYear(), d.getMonth() + 1, d.getDate()].map((n) => String(n).padStart(2, "0")).join("-"); };

  const lines = (mark) => (e) => marked(e, mark);
  const blocks = [
    [t("To-do", "Дело"), "check", "todo task дело задача", run(lines("- [ ] "))],
    [t("List", "Список"), "list", "list bullet список", run(lines("- "))],
    [t("Numbered", "Нумерованный"), "number", "number ordered нумерованный номер", run(lines("1. "))],
    ...[1, 2, 3].map((n) => [t(`Heading ${n}`, `Заголовок ${n}`), `h${n}`, `h${n} heading title заголовок`, run(lines(`${"#".repeat(n)} `))]),
    [t("Quote", "Цитата"), "quote", "quote цитата", run(lines("> "))],
    [t("Callout", "Выноска"), "callout", "callout note выноска", run(inserted("> [!NOTE] "))],
    [t("Table", "Таблица"), "table", "table таблица", run(inserted("|  |  |\n|---|---|\n|  |  |\n", 24))],
    [t("Code", "Код"), "code", "code код", run(inserted("```\n\n```\n", 5))],
    [t("Date", "Дата"), "calendar", "date today дата сегодня", () => run(inserted(today()))()],
    [t("Rule", "Черта"), "rule", "line divider rule черта линия", run(inserted("---\n"))],
    [t("Picture", "Картинка"), "photo", "image picture photo картинка фото", () => pick()],
    [t("Link to a note", "Ссылка на заметку"), "link", "link ссылка", run(inserted("[["))],
  ];

  function ask() {
    const { s, a, b } = now(), line = s.slice(s.lastIndexOf("\n", a - 1) + 1, a);
    if (a !== b || isCode(view)) return null;
    let m = /\[\[([^\]\n]*)$/.exec(line);
    if (m) {
      const q = m[1].trim().toLowerCase(), found = titles().filter((x) => x.toLowerCase().includes(q)).slice(0, 8);
      if (q && !found.some((x) => x.toLowerCase() === q)) found.push(m[1].trim());
      const rest = s.startsWith("]]", a) ? 2 : 0;
      return { from: a - m[0].length, list: found.map((x) => [x, "note", () => { apply(put(now(), a - m[0].length, a + rest, `[[${x}]]`)); view.focus(); }]) };
    }
    m = /(?:^|\s)\/([\p{L}\p{N}]*)$/u.exec(line);
    if (!m) return null;
    const q = m[1].toLowerCase(), from = a - m[1].length - 1;
    return { from, list: blocks.filter((b) => !q || b[0].toLowerCase().startsWith(q) || b[2].split(" ").some((k) => k.startsWith(q))).map((b) => [b[0], b[1], () => { apply(put(now(), from, a, "")); b[3](); }]) };
  }
  function place(offset) {
    view.requestMeasure({ key: offers, read: (v) => [v.coordsAtPos(offset), root.getBoundingClientRect()], write: ([b, o]) => {
      if (!b) return;
      const bottom = window.visualViewport?.height ?? innerHeight, over = b.bottom + 270 > bottom && b.top > 270;
      offers.style.left = `${Math.max(0, Math.min(b.left - o.left, o.width - offers.offsetWidth))}px`;
      offers.style.top = over ? "" : `${b.bottom - o.top + 6}px`;
      offers.style.bottom = over ? `${o.bottom - b.top + 6}px` : "";
    } });
  }
  function offer() {
    const a = dismissed || !view.hasFocus ? null : ask();
    offers.hidden = !a?.list.length;
    if (offers.hidden) { choices = []; return; }
    if (asked !== a.from) at = 0;
    asked = a.from; choices = a.list; at = Math.min(at, choices.length - 1);
    offers.replaceChildren(...choices.map(([name, symbol, act], i) => el("button", { type: "button", role: "option", tabindex: "-1", "aria-selected": String(i === at), onpointerdown: (e) => e.preventDefault(), onclick: act }, sign(symbol), name)));
    offers.children[at].scrollIntoView({ block: "nearest" });
    place(a.from);
  }
  const move = (d) => () => { if (!choices.length) return false; at = (at + d + choices.length) % choices.length; offer(); return true; };
  const take = () => { if (!choices.length) return false; choices[at][2](); return true; };

  const view = new EditorView({ parent: root, state: EditorState.create({ doc: body, extensions: [
    history(), looks, settle, EditorView.lineWrapping, EditorState.tabSize.of(4), placeholder(t("Write. “/” inserts, “[[” links", "Пишите. «/» — вставить, «[[» — сослаться")),
    // The bar above and the keys below lie over the page.
    EditorView.scrollMargins.of(() => ({ top: 76, bottom: 90 })),
    EditorView.contentAttributes.of({ spellcheck: "true", autocorrect: "on", autocapitalize: "sentences", "aria-label": t("Text of the note", "Текст заметки") }),
    Prec.highest(keymap.of([
      { key: "ArrowDown", run: move(1) }, { key: "ArrowUp", run: move(-1) }, { key: "Enter", run: take }, { key: "Tab", run: take },
      { key: "Escape", run: () => { if (!choices.length) return false; dismissed = true; offer(); return true; } },
    ])),
    keymap.of([
      { key: "Enter", run: key(returned), shift: (v) => apply(inserted("\n")(now(v)), v) }, { key: "Backspace", run: key(erased) },
      { key: "Tab", run: key((e) => indented(e, false)), shift: key((e) => indented(e, true)) },
      { key: "Mod-b", run: (v) => apply(wrapped(now(v), "**"), v) }, { key: "Mod-i", run: (v) => apply(wrapped(now(v), "*"), v), preventDefault: true },
      // A plain new line: the editor would indent it like code.
      { key: "Enter", run: (v) => apply(inserted("\n")(now(v)), v) },
      ...historyKeymap, ...defaultKeymap,
    ]),
    EditorView.inputHandler.of((v, from, to, text) => {
      const s = v.state.selection.main;
      return !v.composing && from === s.from && to === s.to && key((e) => typed(e, text))(v);
    }),
    EditorView.domEventHandlers({
      paste: (e, v) => pictures(e, e.clipboardData) || (key((x) => pasted(x, e.clipboardData?.getData("text/plain") ?? ""))(v) && (e.preventDefault(), true)),
      drop: (e) => pictures(e, e.dataTransfer),
      focus: (_, v) => { setTimeout(() => v.dispatch({ effects: focused.of(v.hasFocus) })); },
      blur: (_, v) => { setTimeout(() => { v.dispatch({ effects: focused.of(v.hasFocus) }); offer(); }, 100); },
    }),
    EditorView.updateListener.of((u) => {
      if (u.docChanged) { dismissed = false; changed(); }
      if (u.docChanged || u.selectionSet) queueMicrotask(offer);
    }),
  ] }) });
  root.append(offers);
  // The empty rest of the page belongs to the text.
  root.addEventListener("mousedown", (e) => { if (e.target === root) { e.preventDefault(); view.dispatch({ selection: { anchor: view.state.doc.length } }); view.focus(); } });
  function pictures(e, from) {
    const p = [...(from?.files ?? [])].filter((f) => f.type.startsWith("image/"));
    if (!p.length || from.getData("text/plain")) return false;
    e.preventDefault();
    paste(p);
    return true;
  }

  const button = (name, symbol, act) => el("button", { type: "button", class: "key", "aria-label": name, title: name, onpointerdown: (e) => e.preventDefault(), onclick: act }, sign(symbol));
  const keys = el("div", { class: "keys", role: "toolbar", "aria-label": t("Formatting", "Оформление") },
    button(t("Undo", "Отменить"), "undo", () => { undo(view); view.focus(); }),
    blocks.slice(0, 2).map((b) => button(b[0], b[1], b[3])), button(t("Indent", "Вложить"), "deeper", run((e) => indented(e, false))), button(t("Outdent", "Вынести"), "outer", run((e) => indented(e, true))),
    button(blocks[13][0], "link", blocks[13][3]), button(blocks[12][0], "photo", blocks[12][3]),
    button(t("Bold", "Жирный"), "B", run(wrap("**"))), button(t("Italic", "Курсив"), "I", run(wrap("*"))), button(t("Highlight", "Выделить"), "mark", run(wrap("=="))), blocks.slice(2, 12).map((b) => button(b[0], b[1], b[3])));
  return {
    root, keys, view, get text() { return view.state.doc.toString(); },
    /** Changed from outside; the cursor stays as near as it can. */
    set: (s) => { const { a } = now(); apply({ s, a: Math.min(a, s.length), b: Math.min(a, s.length) }); },
    focus: (i) => { view.focus(); if (i !== undefined) view.dispatch({ selection: { anchor: Math.min(i, view.state.doc.length) }, effects: EditorView.scrollIntoView(Math.min(i, view.state.doc.length), { y: "nearest", yMargin: 90 }) }); },
    insert: (s) => apply(inserted(s)(now())), leave: () => view.destroy(),
  };
}
const sign = (s) => (/^(h\d|B|I)$/.test(s) ? el("span", { class: `sign ${s}`, "aria-hidden": "true" }, s.toUpperCase()) : icon(s, 20));
