// What the keys do to the text, by the rules of the apps: see NoteEditing.swift. An edit is the text `s` with `a` to `b` chosen.
// null: the key does what it always does.
const HEAD = /^([ \t]*)(?:#{1,6} |[-*+] \[[ xX]\] |[-*+] |\d+[.)] |> )?/;
const RULE = /^[ \t]*(?:-{3,}|\*{3,}|_{3,})[ \t]*$/;
const PICTURE = /^[ \t]*!\[[^\]\n]*\]\((?:\/api\/img\?id=|picture:)[^)\s]+\)[ \t]*$/;
const LINK = /(!?)(?:\[\[(?:[^\]|\n]*\|)?([^\]\n]+)\]\]|\[([^\]\n]*)\]\([^)\n]+\))/g;

const edit = (s, a, b = a) => ({ s, a, b });
/** `text` instead of what is between; the cursor behind it. */
export const put = ({ s }, from, to, text, back = 0) => edit(s.slice(0, from) + text + s.slice(to), from + text.length - back);
const lineOf = (s, i) => { const from = s.lastIndexOf("\n", i - 1) + 1, to = s.indexOf("\n", i); return [from, to < 0 ? s.length : to]; };
const linesOf = ({ s, a, b }) => [lineOf(s, a)[0], lineOf(s, b > a && s[b - 1] === "\n" ? b - 1 : b)[1]];

export function returned(e) {
  if (e.a !== e.b) return null;
  const [from, to] = lineOf(e.s, e.a), m = /^(\s*)([-*+] \[[ xX]\] |[-*+] |(\d{1,9})([.)]) |> )(.*)$/.exec(e.s.slice(from, e.a));
  if (!m) return null;
  if (!m[5] && !e.s.slice(e.a, to).trim()) return numbered((m[1] && m[2] !== "> " && indented(e, true)) || put(e, from, e.a, ""));
  const next = m[3] ? `${Number(m[3]) + 1}${m[4]} ` : m[2].includes("[") ? `${m[2].slice(0, 2)}[ ] ` : m[2];
  return numbered(put(e, e.a, e.a, `\n${m[1]}${next}`));
}
/** The numbers after the cursor's line go on from it. */
function numbered(e) {
  const [from, to] = lineOf(e.s, e.a), m = /^( *)(\d{1,8})[.)] /.exec(e.s.slice(from, to));
  if (!m) return e;
  let n = Number(m[2]), s = e.s, at = to + 1;
  while (at < s.length) {
    const [x, y] = lineOf(s, at), l = s.slice(x, y), space = /^ */.exec(l)[0].length, d = /^ *(\d{1,8})[.)] /.exec(l);
    if (space > m[1].length && l.trim()) { at = y + 1; continue; }
    if (space !== m[1].length || !d) break;
    n++;
    s = s.slice(0, x + space) + n + s.slice(x + space + d[1].length);
    at = lineOf(s, x)[1] + 1;
  }
  return edit(s, e.a);
}

/** Backspace where the sign before the cursor is not to be seen: the mark goes as a whole. */
export function erased(e) {
  if (e.a !== e.b || !e.a) return null;
  const [from] = lineOf(e.s, e.a), before = e.s.slice(from, e.a);
  if (PICTURE.test(before)) return put(e, from, e.a, "");
  const m = /^([ \t]*)(?:[-*+] \[[ xX]\] |[-*+] |\d{1,9}[.)] |((?:> ?)*)> ?|#{1,6} )$/.exec(before);
  if (m) return (m[2] === undefined && m[1] && indented(e, true)) || put(e, from, e.a, m[1] + (m[2] ?? ""));
  for (const k of ["**", "~~", "==", "*", "`"]) if (before.endsWith(k) && e.s.startsWith(k, e.a)) return put(e, e.a - k.length, e.a + k.length, "");
  if (/(?:\)|\]\])$/.test(before)) for (const l of before.matchAll(LINK)) if (!l[1] && l.index + l[0].length === before.length) return put(e, from + l.index, e.a, l[2] ?? l[3]);
  return null;
}

/** A sign typed over chosen words stands on both sides of them. */
export function typed(e, text) {
  const chosen = e.s.slice(e.a, e.b), [from] = lineOf(e.s, e.a), before = e.s.slice(from, e.a);
  if (chosen) {
    const pair = { "*": ["*", "*"], _: ["_", "_"], "`": ["`", "`"], "~": ["~~", "~~"], "=": ["==", "=="], "[": ["[", "]"] }[text];
    if (!pair || chosen.includes("\n")) return null;
    return edit(e.s.slice(0, e.a) + pair[0] + chosen + pair[1] + e.s.slice(e.b), e.a + pair[0].length, e.b + pair[0].length);
  }
  if (text && !text.startsWith("\n") && PICTURE.test(before)) return put(e, e.a, e.a, `\n${text}`);
  const m = text === " " && /^([ \t]*)(?:[-*+] )?\[\]$/.exec(before);
  return m ? put(e, from, e.a, `${m[1]}- [ ] `) : null;
}

/** An address pasted over chosen words makes them a link. */
export function pasted(e, text) {
  const chosen = e.s.slice(e.a, e.b), u = text.trim();
  if (!chosen.trim() || /[\n[\]]|:\/\//.test(chosen) || !/^https?:\/\/[^\s()<>]+$/.test(u)) return null;
  const [from] = lineOf(e.s, e.a);
  for (const l of e.s.slice(from, lineOf(e.s, e.a)[1]).matchAll(LINK)) if (from + l.index < e.b && from + l.index + l[0].length > e.a) return null;
  return put(e, e.a, e.b, `[${chosen}](${u})`);
}

/** The chosen items go under the one above, or back. */
export function indented(e, outward) {
  const [from, to] = linesOf(e), all = e.s.slice(from, to).split("\n");
  if (!all.some((l) => /^\s*(?:[-*+]|\d{1,9}[.)])\s/.test(l))) return null;
  const step = /^\s*\d/.test(all[0]) ? 3 : 2;
  const done = all.map((l) => (!outward ? (l ? " ".repeat(step) + l : l) : l.startsWith("\t") ? l.slice(1) : l.slice(Math.min(step, /^ */.exec(l)[0].length))));
  const text = done.join("\n"), first = done[0].length - all[0].length, a = Math.max(from, e.a + first);
  return edit(e.s.slice(0, from) + text + e.s.slice(to), a, e.a === e.b ? a : Math.max(a, e.b + text.length - (to - from)));
}

/** Every chosen line gets this in front, in place of another mark; taken off when all have it. */
export function marked(e, mark) {
  const [from, to] = linesOf(e), all = e.s.slice(from, to).split("\n"), off = all.every((l) => HEAD.exec(l)[0].trimStart() === mark);
  const text = all.map((l) => l.replace(HEAD, (_, space) => space + (off ? "" : mark))).join("\n"), s = e.s.slice(0, from) + text + e.s.slice(to);
  return e.a === e.b ? edit(s, Math.min(from + text.length, Math.max(from, e.a + text.length - (to - from)))) : edit(s, from, from + text.length);
}

export function wrapped(e, mark) {
  const n = mark.length, { s } = e;
  let { a, b } = e;
  while (a < b && /\s/.test(s[a])) a++;
  while (b > a && /\s/.test(s[b - 1])) b--;
  const said = s.slice(a, b), stars = (i, d) => { let k = 0; while (k < 3 && s[i + k * d] === "*") k++; return k; };
  if (said.includes("\n")) {
    const parts = said.split("\n").map((l) => { const h = HEAD.exec(l)[0], w = l.slice(h.length).trim(); return { l, h, w, on: w.length > 2 * n && w.startsWith(mark) && w.endsWith(mark) }; });
    const off = parts.every((p) => !p.w || p.on);
    const text = parts.map((p) => (!p.w || (p.on && !off) ? p.l : p.h + (off ? p.w.slice(n, -n) : mark + p.w + mark))).join("\n");
    return edit(s.slice(0, a) + text + s.slice(b), a, a + text.length);
  }
  const beside = mark[0] === "*" ? [stars(a - 1, -1), stars(b, 1)].every((k) => (n === 1 ? k % 2 === 1 : k >= 2)) : a >= n && s.slice(a - n, a) === mark && s.slice(b, b + n) === mark;
  if (beside) return edit(s.slice(0, a - n) + said + s.slice(b + n), a - n, b - n);
  if (said.length > 2 * n && said.startsWith(mark) && said.endsWith(mark) && (n > 1 || said[1] !== "*")) return edit(s.slice(0, a) + said.slice(n, -n) + s.slice(b), a, b - 2 * n);
  return edit(s.slice(0, a) + mark + said + mark + s.slice(b), a + n, b + n);
}

/** The marks at the start of a line that are drawn instead of shown. */
export const hiddenLead = (line) => (RULE.test(line) ? 0 : /^[ \t]*(?:(?:>[ \t]?)+(?:[-*+] (?:\[[ xX]\] )?)?|[-*+][ \t]+(?:\[[ xX]\][ \t]+)?)/.exec(line)?.[0].length ?? 0);
/** Where a cursor among them belongs: behind them, or on its way left at the end of the line above. `from` is where the line begins. */
export function settled(line, from, at, old) {
  const lead = hiddenLead(line);
  if (at - from >= lead) return at;
  return old === from + lead && at === old - 1 && at > from && from > 0 ? from - 1 : from + lead;
}

// MARK: What there is to be seen

const INLINE = [
  ["code", /(`+)(?!`)(.+?)(?<!`)\1(?!`)/], ["wiki", /(\[\[)([^\]\n]+)(\]\])/], ["link", /(?<!!)(\[)([^\]\n]*)(\]\([^)\n]+\))/], ["address", /https?:\/\/[^\s<>)\]]+/],
  ["strong", /(\*\*|(?<!\w)__)(?=\S)(.+?)(?<=\S)\1(?!\*)/], ["gone", /(~~)(?=\S)(.+?)(?<=\S)~~/], ["mark", /(==)(?=[^\s=])(.+?)(?<=[^\s=])==/],
  ["em", /(?<![*\\])(\*)(?=[^\s*])((?:[^*\n]|\*\*[^*\n]+\*\*)+?)(?<=\S)\*(?!\*)/], ["em", /(?<![\w_\\])(_)(?=[^\s_])([^_\n]+?)(?<=\S)_(?![\w_])/],
];
/** The marks inside a line: `kind`, the whole from `a` to `b`, and in it the words from `x` to `y`. */
export function inline(text, at = 0) {
  const out = [];
  let rest = 0;
  while (rest < text.length) {
    let best;
    for (const [kind, r] of INLINE) {
      const g = new RegExp(r.source, "g");
      g.lastIndex = rest;
      const m = g.exec(text);
      if (m && (!best || m.index < best.m.index)) best = { kind, m };
    }
    if (!best) break;
    const { kind, m } = best, a = m.index, b = a + m[0].length, open = kind === "address" ? 0 : m[1].length, x = a + open, y = kind === "address" ? b : x + m[2].length;
    out.push({ kind, a: at + a, b: at + b, x: at + x, y: at + y });
    if (!["code", "wiki", "link", "address"].includes(kind)) out.push(...inline(text.slice(x, y), at + x));
    rest = b;
  }
  return out;
}

/** Every line and what it is, with where it begins. */
export function blocks(text) {
  const out = [], all = text.split("\n");
  let from = 0, fence = null, front = all[0]?.trim() === "---" && all.indexOf("---", 1);
  const row = (l) => /^\|/.test(l ?? ""), bar = (l) => /^\|[ \t:|-]*-[ \t:|-]*$/.test(l ?? "");
  for (let i = 0; i < all.length; from += all[i].length + 1, i++) {
    const l = all[i], add = (kind, more) => out.push({ kind, from, to: from + l.length, ...more });
    if (front > 0 && i <= front) { add("front"); continue; }
    const f = /^ {0,3}(`{3,}|~{3,})(.*)$/.exec(l);
    if (fence) {
      const end = f && f[1][0] === fence.mark[0] && f[1].length >= fence.mark.length && !f[2].trim();
      add("code", { first: fence.from, edge: end ? "last" : null });
      if (end) fence = null;
    } else if (f && !(f[1][0] === "`" && f[2].includes("`"))) { fence = { mark: f[1], from }; add("code", { first: from, edge: "first", marks: l.indexOf(f[1]) + f[1].length }); }
    else if (row(l) && bar(all[i + 1])) {
      const start = from;
      let end = i + 1;
      while (row(all[end + 1])) end++;
      const said = all.slice(i, end + 1).join("\n");
      out.push({ kind: "table", from: start, to: start + said.length, text: said });
      from = start + said.length - all[end].length;
      i = end;
    } else if (RULE.test(l)) add("rule");
    else if (PICTURE.test(l)) add("picture", { address: /\(([^)]+)\)/.exec(l)[1] });
    else {
      const h = /^(#{1,6})[ \t]+(?=\S)/.exec(l), q = /^[ \t]*(?:>[ \t]?)+/.exec(l)?.[0] ?? "", m = !h && /^([ \t]*)([-*+]|\d{1,9}[.)])([ \t]+)(?:\[([ xX])\][ \t]+)?/.exec(l.slice(q.length));
      const lead = h ? h[0].length : q.length + (m ? m[0].length : 0);
      add("text", { level: h?.[1].length ?? 0, quote: q.length, bars: q.replace(/[^>]/g, "").length, lead,
        item: m && { at: q.length + m[1].length, depth: Math.min(6, Math.round(m[1].replaceAll("\t", "  ").length / 2)), number: /\d/.test(m[2]), done: m[4] === undefined ? null : m[4] !== " ", box: lead - m[3].length },
        inside: inline(l.slice(lead), from + lead) });
    }
  }
  return out;
}
