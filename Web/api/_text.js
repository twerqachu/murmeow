/** Without code and addresses, where nothing is a link or a tag. */
const prose = (s) => s.replace(/```[\s\S]*?(?:```|$)/g, " ").replace(/`[^`\n]+`/g, " ").replace(/https?:\/\/\S+/g, " ");

/** As `NoteMarks.tags` in the app. */
export function tags(body) {
  const out = new Set(), add = (s) => { const t = s.toLowerCase().replace(/^[\s'"#]+|[\s'"#]+$/g, ""); if (t && !/^\p{N}+$/u.test(t)) out.add(t); };
  const lines = body.split("\n"), end = lines[0] === "---" ? lines.indexOf("---", 1) : -1;
  if (end > 0) lines.slice(1, end).find((l) => /^tags:/i.test(l))?.slice(5).replace(/^[\s[\]]+|[\s[\]]+$/g, "").split(",").forEach(add);
  for (const m of prose(body).matchAll(/(?:^|[\s(>])#([\p{L}\p{N}][\p{L}\p{N}_/-]{0,31})/gmu)) add(m[1]);
  return out;
}

/** "Work/Plan.md" → "Plan". */
export const title = (id) => id.split("/").pop().replace(/\.md$/i, "");
export const folder = (id) => id.split("/").slice(0, -1).join("/");

/** Links to a renamed note follow it. */
export const relink = (body, from, to) => body.replace(/\[\[([^\]|#\n]+)((?:#[^\]|\n]*)?(?:\|[^\]\n]+)?)\]\]/g, (all, name, rest) => (name.trim().toLowerCase() === from.toLowerCase() ? `[[${to}${rest}]]` : all));
