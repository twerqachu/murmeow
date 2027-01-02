import { el } from "./dom.js";

/** The Markdown of the app, see NoteBlock.swift. Everything goes in as text, and nothing is fetched from elsewhere:
    `picture` gives the address of a picture of the note, `link` that of another note, or nothing. */
export function markdown(body, { picture = () => null, link = () => null } = {}) {
  const lines = body.split("\n"), out = el("div", { class: "note" });
  let i = 0, text = [];
  if (lines[0]?.trim() === "---") { const end = lines.findIndex((l, n) => n > 0 && l.trim() === "---"); if (end > 0) i = end + 1; }
  const say = (s) => inline(s, link);
  const close = () => { if (text.length) out.append(el("p", {}, say(text.join("\n")))); text = []; };
  const cells = (l) => l.trim().replace(/^\|/, "").replace(/\|$/, "").split("|").map((c) => c.trim());
  const item = (line, mark, s, extra) => {
    const level = Math.min(6, Math.floor(line.match(/^\s*/)[0].replaceAll("\t", "  ").length / 2)), e = el("div", { class: "item" }, mark, el("div", { class: extra }, say(s)));
    e.dataset.level = level;
    out.append(e);
  };
  for (; i < lines.length; i++) {
    const line = lines[i], s = line.trim();
    let m;
    if (!s) close();
    else if (s.startsWith("```")) {
      close();
      const code = [];
      while (++i < lines.length && lines[i].trim() !== "```") code.push(lines[i]);
      out.append(el("pre", {}, code.join("\n")));
    } else if (s.startsWith(">")) {
      close();
      const said = [];
      for (; i < lines.length && lines[i].trim().startsWith(">"); i++) said.push(lines[i].trim().slice(1).trim());
      i--;
      m = /^\[!(\w+)\][+-]?\s*(.*)$/.exec(said[0]);
      if (m) said.splice(0, 1, ...(m[2] ? [`**${m[2]}**`] : []));
      out.append(el("blockquote", { class: m ? "callout" : null }, say(said.join("\n"))));
    } else if (s.includes("|") && /^[|\-: \t]+$/.test(lines[i + 1] ?? "") && lines[i + 1].includes("-") && lines[i + 1].includes("|")) {
      close();
      const rows = [cells(s)];
      for (i += 2; i < lines.length && lines[i].includes("|"); i++) rows.push(cells(lines[i]));
      i--;
      out.append(el("div", { class: "wide" }, el("table", {}, rows.map((r, n) => el("tr", {}, rows[0].map((_, c) => el(n ? "td" : "th", {}, say(r[c] ?? ""))))))));
    } else if ((m = /^!\[([^\]]*)\]\(picture:([0-9a-f-]{36})\)$/i.exec(s))) {
      close();
      const src = picture(m[2].toLowerCase());
      if (src) out.append(el("img", { class: "picture", src, alt: m[1] }));
    } else if (/^(-{3,}|\*{3,}|_{3,})$/.test(s)) { close(); out.append(el("hr")); }
    else if ((m = /^(#{1,6})\s+(.*)$/.exec(s))) { close(); out.append(el(`h${Math.min(6, m[1].length + 1)}`, { class: "head" }, say(m[2]))); }
    else if ((m = /^[-*+] \[([ xX])\](?:\s+(.*))?$/.exec(s))) { close(); item(line, el("input", { type: "checkbox", disabled: true, checked: m[1] !== " " }), m[2] ?? "", m[1] === " " ? null : "done"); }
    else if ((m = /^[-*+]\s+(.*)$/.exec(s))) { close(); item(line, el("span", { class: "quiet" }, "—"), m[1]); }
    else if ((m = /^(\d{1,9}[.)])\s+(.*)$/.exec(s))) { close(); item(line, el("span", { class: "quiet" }, m[1]), m[2]); }
    else text.push(s);
  }
  close();
  return out;
}

const MARKS = [
  [/`([^`\n]+)`/g, (m) => el("code", {}, m[1])],
  [/\[\[([^[\]|\n]+)(?:\|([^[\]\n]+))?\]\]/g, (m, link) => {
    const name = m[1].split("#")[0].trim().split("/").pop().replace(/\.md$/i, ""), to = link(name);
    return to ? el("a", { href: to }, m[2] ?? name) : el("span", {}, m[2] ?? name);
  }],
  [/\[([^[\]\n]+)\]\((https?:\/\/[^\s)]+|mailto:[^\s)]+)\)/g, (m) => out(m[2], m[1])],
  [/https?:\/\/[^\s<>)\]]+[^\s<>)\].,;:!?]/g, (m) => out(m[0], m[0])],
  [/\*\*([^\n]+?)\*\*/g, (m, l) => el("strong", {}, inline(m[1], l))],
  [/~~([^\n]+?)~~/g, (m, l) => el("s", {}, inline(m[1], l))],
  [/==([^\n]+?)==/g, (m, l) => el("mark", {}, inline(m[1], l))],
  [/\*([^*\s][^*\n]*?)\*/g, (m, l) => el("em", {}, inline(m[1], l))],
];
const out = (href, text) => el("a", { href, target: "_blank", rel: "noopener noreferrer" }, text);

/** Each mark is looked for again only behind the place it was found at, so a long line full of them stays quick. */
function inline(s, link) {
  const all = [], next = [];
  let at = 0;
  while (at < s.length) {
    let first = -1;
    for (const [n, [mark]] of MARKS.entries()) {
      if (next[n] === undefined || next[n]?.index < at) { mark.lastIndex = at; next[n] = mark.exec(s); }
      if (next[n] && (first < 0 || next[n].index < next[first].index)) first = n;
    }
    if (first < 0) break;
    const m = next[first];
    all.push(s.slice(at, m.index), MARKS[first][1](m, link));
    at = m.index + m[0].length;
  }
  if (at < s.length) all.push(s.slice(at));
  return all;
}
