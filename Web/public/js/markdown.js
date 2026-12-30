import { el } from "./dom.js";

/** The Markdown of the app, see NoteBlock.swift. Everything goes in as text, and nothing is fetched from elsewhere:
    `picture` gives the address of a picture of the note, `link` makes a link to another note, `tick` is told the line of a task,
    `field` may draw "Label: value" its own way, and `sealed` fills in a picture of a locked note. */
export function markdown(body, { picture = (id) => id, link = (name, text) => el("span", {}, text), tick, field, sealed } = {}) {
  const lines = body.split("\n"), out = el("div", { class: "note" });
  let i = 0, text = [];
  // With the last line of each, so that it can be found in the text.
  const add = (e, line) => { e.dataset.line = line; out.append(e); };
  if (lines[0]?.trim() === "---") { const end = lines.findIndex((l, n) => n > 0 && l.trim() === "---"); if (end > 0) i = end + 1; }
  const say = (s) => inline(s, link);
  const close = () => { if (text.length) add(el("p", {}, say(text.join("\n"))), i - 1); text = []; };
  const cells = (l) => l.trim().replace(/^\|/, "").replace(/\|$/, "").split("|").map((c) => c.trim());
  const item = (line, mark, s, extra) => {
    const level = Math.min(6, Math.floor(line.match(/^\s*/)[0].replaceAll("\t", "  ").length / 2)), e = el("div", { class: "item" }, mark, el("div", { class: extra }, say(s)));
    e.dataset.level = level;
    if (level % 2 && mark.className === "m-dot") mark.className += " m-ring";
    add(e, i);
  };
  for (; i < lines.length; i++) {
    const line = lines[i], s = line.trim();
    let m;
    if (!s) close();
    else if (s.startsWith("```")) {
      close();
      const code = [];
      while (++i < lines.length && lines[i].trim() !== "```") code.push(lines[i]);
      add(el("pre", {}, code.join("\n")), i - 1);
    } else if (s.startsWith(">")) {
      close();
      const said = [];
      for (; i < lines.length && lines[i].trim().startsWith(">"); i++) said.push(lines[i].trim().slice(1).trim());
      i--;
      m = /^\[!(\w+)\][+-]?\s*(.*)$/.exec(said[0]);
      if (m) said.splice(0, 1, ...(m[2] ? [`**${m[2]}**`] : []));
      add(el("blockquote", { class: m ? "callout" : null }, say(said.join("\n"))), i);
    } else if (s.includes("|") && /^[|\-: \t]+$/.test(lines[i + 1] ?? "") && lines[i + 1].includes("-") && lines[i + 1].includes("|")) {
      close();
      const rows = [cells(s)];
      for (i += 2; i < lines.length && lines[i].includes("|"); i++) rows.push(cells(lines[i]));
      i--;
      add(el("div", { class: "wide" }, el("table", {}, rows.map((r, n) => el("tr", {}, rows[0].map((_, c) => el(n ? "td" : "th", {}, say(r[c] ?? ""))))))), i);
    } else if ((m = /^!\[([^\]]*)\]\(\/api\/img\?id=([^)\s&]+)\)$/.exec(s))) {
      close();
      out.append(el("img", { class: "picture", src: picture(`/api/img?id=${m[2]}`), alt: m[1], loading: "lazy" }));
    } else if (sealed && (m = /^!\[([^\]]*)\]\(picture:([0-9a-f-]{36})\)$/i.exec(s))) {
      close();
      const img = el("img", { class: "picture", alt: m[1] });
      out.append(img);
      sealed(m[2], img);
    } else if (/^(-{3,}|\*{3,}|_{3,})$/.test(s)) { close(); out.append(el("hr")); }
    else if ((m = /^(#{1,6})\s+(.*)$/.exec(s))) { close(); add(el(`h${Math.min(6, m[1].length + 1)}`, { class: "head" }, say(m[2])), i); }
    else if ((m = /^[-*+] \[([ xX])\](?:\s+(.*))?$/.exec(s))) { close(); item(line, el("input", { type: "checkbox", disabled: !tick, checked: m[1] !== " ", "aria-label": m[2] ?? "", onchange: ((n) => () => tick(n))(i) }), m[2] ?? "", m[1] === " " ? null : "done"); }
    else if ((m = /^[-*+]\s+(.*)$/.exec(s))) { close(); const f = field?.(m[1]); if (f) add(f, i); else item(line, el("span", { class: "m-dot" }), m[1]); }
    else if ((m = /^(\d{1,9}[.)])\s+(.*)$/.exec(s))) { close(); item(line, el("span", { class: "quiet" }, m[1]), m[2]); }
    else text.push(s);
  }
  close();
  return out;
}

const MARKS = [
  [/`([^`\n]+)`/, (m) => el("code", {}, m[1])],
  [/\[\[([^\]|\n]+)(?:\|([^\]\n]+))?\]\]/, (m, link) => {
    const name = m[1].split("#")[0].trim();
    return link(name, m[2] ?? name.split("/").pop().replace(/\.md$/i, ""));
  }],
  [/\[([^\]\n]+)\]\((https?:\/\/[^\s)]+|mailto:[^\s)]+)\)/, (m) => out(m[2], m[1])],
  [/https?:\/\/[^\s<>)\]]+[^\s<>)\].,;:!?]/, (m) => out(m[0], m[0])],
  [/\*\*([^\n]+?)\*\*/, (m, l) => el("strong", {}, inline(m[1], l))],
  [/~~([^\n]+?)~~/, (m, l) => el("s", {}, inline(m[1], l))],
  [/==([^\n]+?)==/, (m, l) => el("mark", {}, inline(m[1], l))],
  [/\*([^*\s][^*\n]*?)\*/, (m, l) => el("em", {}, inline(m[1], l))],
];
const out = (href, text) => el("a", { href, target: "_blank", rel: "noopener noreferrer" }, text);

function inline(s, link) {
  const all = [];
  while (s) {
    let first, make;
    for (const [mark, f] of MARKS) { const m = mark.exec(s); if (m && (!first || m.index < first.index)) [first, make] = [m, f]; }
    if (!first) { all.push(s); break; }
    all.push(s.slice(0, first.index), make(first, link));
    s = s.slice(first.index + first[0].length);
  }
  return all;
}
