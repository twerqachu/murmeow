import { el, icon, t } from "./dom.js";

// A plain text field with the same text, styled, behind it: the browser keeps its own selection, undo and spelling.
const MARKS = /(`[^`\n]+`)|(\*\*[^\n]+?\*\*)|(~~[^\n]+?~~)|(==[^\n]+?==)|(\*[^*\s][^*\n]*?\*)|(\[\[[^\]\n]+\]\]|!?\[[^\]\n]*\]\([^\s)]+\)|https?:\/\/\S+)/g;
const KINDS = [null, "code", "strong", "gone", "mark", "em", "link"];
function words(s) {
  const out = [];
  let from = 0;
  for (const m of s.matchAll(MARKS)) {
    const k = KINDS[m.findIndex((g, i) => i && g !== undefined)];
    out.push(s.slice(from, m.index), el("span", { class: `s-${k}` }, m[0]));
    from = m.index + m[0].length;
  }
  return [...out, s.slice(from)];
}
function styled(text) {
  let code = false;
  return text.split("\n").flatMap((l, i) => {
    const nl = i ? ["\n"] : [], fence = l.trim().startsWith("```");
    if (fence || code) { if (fence) code = !code; return [...nl, el("span", { class: "s-code" }, l)]; }
    const m = /^(\s*(?:#{1,6} |[-*+] \[[ xX]\] |[-*+] |\d+[.)] |>+ ?))(.*)$/.exec(l);
    if (!m) return [...nl, ...words(l)];
    return [...nl, el("span", { class: "s-faint" }, m[1]), el("span", { class: /^\s*#/.test(m[1]) ? "s-strong" : /\[[xX]\]/.test(m[1]) ? "s-gone" : null }, words(m[2]))];
  });
}

const HEAD = /^(\s*)(?:#{1,6} |[-*+] \[[ xX]\] |[-*+] |\d+[.)] |> )?/;

/** `titles` for the links, `pick` opens the choice of a picture, `changed` is told of every change. */
export function editor(body, { titles, pick, paste, changed }) {
  const field = el("textarea", { value: body, spellcheck: true, autocapitalize: "sentences", "aria-label": t("Text of the note", "Текст заметки"), placeholder: t("Write. “/” inserts, “[[” links", "Пишите. «/» — вставить, «[[» — сослаться") });
  const look = el("div", { class: "look", "aria-hidden": "true" }), offers = el("div", { class: "menu offers", role: "listbox", hidden: true });
  const root = el("div", { class: "write" }, look, field, offers);
  let choices = [], at = 0, asked = 0, dismissed = false;

  const show = () => look.replaceChildren(...styled(field.value), "\u200b");
  /** Through the browser, so that it can be undone. */
  function put(from, to, text, start = from + text.length, end = start) {
    field.focus();
    field.setSelectionRange(from, to);
    const before = field.value;
    if (from !== to || text) document.execCommand(text ? "insertText" : "delete", false, text);
    const wanted = before.slice(0, from) + text + before.slice(to);
    if (field.value !== wanted) { field.value = wanted; field.dispatchEvent(new Event("input")); }
    field.setSelectionRange(start, end);
  }
  const lines = () => {
    const v = field.value, from = v.lastIndexOf("\n", field.selectionStart - 1) + 1, stop = v.indexOf("\n", Math.max(field.selectionStart, field.selectionEnd));
    return [from, stop < 0 ? v.length : stop];
  };
  /** Every chosen line gets this in front, in place of another mark; taken off when all have it. */
  function marked(mark) {
    const [from, to] = lines(), all = field.value.slice(from, to).split("\n"), off = all.every((l) => l.trimStart().startsWith(mark));
    const text = all.map((l) => l.replace(HEAD, (_, space) => space + (off ? "" : mark))).join("\n");
    put(from, to, text);
  }
  function wrapped(mark) {
    const v = field.value, n = mark.length;
    let a = field.selectionStart, b = field.selectionEnd;
    while (a < b && /\s/.test(v[a])) a++;
    while (b > a && /\s/.test(v[b - 1])) b--;
    const s = v.slice(a, b);
    if (s.includes("\n")) {
      const all = s.split("\n").map((l) => { const h = HEAD.exec(l)[0], w = l.slice(h.length); return w.trim() ? h + mark + w.trim() + mark : l; }).join("\n");
      return put(a, b, all, a, a + all.length);
    }
    const edge = (i) => v.slice(i, i + n) === mark && (mark !== "*" || v[i - 1] !== "*" && v[i + 1] !== "*");
    if (edge(a - n) && edge(b) && a >= n) return put(a - n, b + n, s, a - n, b - n);
    put(a, b, mark + s + mark, a + n, b + n);
  }
  const inserted = (text, back = 0) => { const a = field.selectionStart; put(a, field.selectionEnd, text, a + text.length - back); };
  const today = () => { const d = new Date(); return [d.getFullYear(), d.getMonth() + 1, d.getDate()].map((n) => String(n).padStart(2, "0")).join("-"); };

  const blocks = [
    [t("To-do", "Дело"), "check", "todo task дело задача", () => marked("- [ ] ")],
    [t("List", "Список"), "list", "list bullet список", () => marked("- ")],
    [t("Numbered", "Нумерованный"), "number", "number ordered нумерованный номер", () => marked("1. ")],
    ...[1, 2, 3].map((n) => [t(`Heading ${n}`, `Заголовок ${n}`), `h${n}`, `h${n} heading title заголовок`, () => marked(`${"#".repeat(n)} `)]),
    [t("Quote", "Цитата"), "quote", "quote цитата", () => marked("> ")],
    [t("Callout", "Выноска"), "callout", "callout note выноска", () => inserted("> [!NOTE] ")],
    [t("Table", "Таблица"), "table", "table таблица", () => inserted("|  |  |\n|---|---|\n|  |  |\n", 24)],
    [t("Code", "Код"), "code", "code код", () => inserted("```\n\n```\n", 5)],
    [t("Date", "Дата"), "calendar", "date today дата сегодня", () => inserted(today())],
    [t("Rule", "Черта"), "rule", "line divider rule черта линия", () => inserted("---\n")],
    [t("Picture", "Картинка"), "photo", "image picture photo картинка фото", () => pick()],
    [t("Link to a note", "Ссылка на заметку"), "link", "link ссылка", () => inserted("[[")],
  ];

  function ask() {
    const a = field.selectionStart, line = field.value.slice(field.value.lastIndexOf("\n", a - 1) + 1, a);
    if (a !== field.selectionEnd) return null;
    let m = /\[\[([^\]\n]*)$/.exec(line);
    if (m) {
      const q = m[1].trim().toLowerCase(), found = titles().filter((x) => x.toLowerCase().includes(q)).slice(0, 8);
      if (q && !found.some((x) => x.toLowerCase() === q)) found.push(m[1].trim());
      const rest = field.value.startsWith("]]", a) ? 2 : 0;
      return { from: a - m[0].length, list: found.map((x) => [x, "note", () => put(a - m[0].length, a + rest, `[[${x}]]`)]) };
    }
    m = /(?:^|\s)\/([\p{L}\p{N}]*)$/u.exec(line);
    if (!m) return null;
    const q = m[1].toLowerCase(), from = a - m[1].length - 1;
    return { from, list: blocks.filter((b) => !q || b[0].toLowerCase().startsWith(q) || b[2].split(" ").some((k) => k.startsWith(q))).map((b) => [b[0], b[1], () => { put(from, a, ""); b[3](); }]) };
  }
  function place(offset) {
    const walk = document.createTreeWalker(look, NodeFilter.SHOW_TEXT), r = document.createRange();
    let n, left = offset;
    while ((n = walk.nextNode()) && left >= n.length) left -= n.length;
    if (!n) return;
    r.setStart(n, left); r.setEnd(n, Math.min(n.length, left + 1));
    const b = r.getBoundingClientRect(), o = root.getBoundingClientRect(), bottom = window.visualViewport?.height ?? innerHeight, over = b.bottom + 270 > bottom && b.top > 270;
    offers.style.left = `${Math.max(0, Math.min(b.left - o.left, o.width - offers.offsetWidth))}px`;
    offers.style.top = over ? "" : `${b.bottom - o.top + 6}px`;
    offers.style.bottom = over ? `${o.bottom - b.top + 6}px` : "";
  }
  function offer() {
    const a = dismissed ? null : ask();
    offers.hidden = !a?.list.length;
    if (offers.hidden) { choices = []; return; }
    if (asked !== a.from) at = 0;
    asked = a.from; choices = a.list; at = Math.min(at, choices.length - 1);
    offers.replaceChildren(...choices.map(([name, symbol, act], i) => el("button", { type: "button", role: "option", tabindex: "-1", "aria-selected": String(i === at), onpointerdown: (e) => e.preventDefault(), onclick: act }, sign(symbol), name)));
    offers.children[at].scrollIntoView({ block: "nearest" });
    place(a.from);
  }

  field.addEventListener("input", () => { dismissed = false; show(); offer(); changed(); });
  field.addEventListener("click", offer);
  field.addEventListener("blur", () => setTimeout(() => { if (document.activeElement !== field) { offers.hidden = true; choices = []; } }, 150));
  field.addEventListener("keydown", (e) => {
    if (e.isComposing) return;
    if (choices.length) {
      const move = { ArrowDown: 1, ArrowUp: -1 }[e.key];
      if (move) { e.preventDefault(); at = (at + move + choices.length) % choices.length; return offer(); }
      if (e.key === "Enter" || e.key === "Tab") { e.preventDefault(); return choices[at][2](); }
      if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); dismissed = true; return offer(); }
    }
    const mark = (e.metaKey || e.ctrlKey) && !e.altKey && { KeyB: "**", KeyI: "*" }[e.code];
    if (mark) { e.preventDefault(); return wrapped(mark); }
    const a = field.selectionStart, from = field.value.lastIndexOf("\n", a - 1) + 1, line = field.value.slice(from, a), item = /^(\s*)([-*+] \[[ xX]\] |[-*+] |(\d+)([.)]) |> )/.exec(line);
    if (e.key === "Enter" && !e.shiftKey && item && a === field.selectionEnd) {
      e.preventDefault();
      if (line === item[0]) return put(from, a, "");
      return put(a, a, `\n${item[1]}${item[3] ? `${Number(item[3]) + 1}${item[4]} ` : item[2].replace(/\[[xX]\]/, "[ ]")}`);
    }
    if (e.key === "Tab" && item) {
      e.preventDefault();
      if (!e.shiftKey) put(from, from, "  ", a + 2); else if (line.startsWith("  ")) put(from, from + 2, "", a - 2);
    }
  });
  for (const [event, files] of [["paste", (e) => e.clipboardData?.files], ["drop", (e) => e.dataTransfer?.files]]) field.addEventListener(event, (e) => {
    const p = [...(files(e) ?? [])].filter((f) => f.type.startsWith("image/"));
    if (p.length) { e.preventDefault(); paste(p); }
  });

  const key = (name, symbol, act) => el("button", { type: "button", class: "key", "aria-label": name, title: name, onpointerdown: (e) => e.preventDefault(), onclick: act }, sign(symbol));
  const keys = el("div", { class: "keys", role: "toolbar", "aria-label": t("Formatting", "Оформление") },
    blocks.slice(0, 2).map((b) => key(b[0], b[1], b[3])), key(blocks[13][0], "link", blocks[13][3]), key(blocks[12][0], "photo", blocks[12][3]),
    key(t("Bold", "Жирный"), "B", () => wrapped("**")), key(t("Italic", "Курсив"), "I", () => wrapped("*")), key(t("Highlight", "Выделить"), "mark", () => wrapped("==")), blocks.slice(2, 12).map((b) => key(b[0], b[1], b[3])));
  show();
  return { root, keys, field, get text() { return field.value; }, insert: (s) => inserted(s) };
}
const sign = (s) => (/^(h\d|B|I)$/.test(s) ? el("span", { class: `sign ${s}`, "aria-hidden": "true" }, s.toUpperCase()) : icon(s, 20));
