// The same rules as in the apps: the cases are those of NoteTests.swift.
import assert from "node:assert/strict";
import { test } from "node:test";
import { blocks, erased, hiddenLead, indented, inline, marked, pasted, returned, settled, typed, wrapped } from "../public/js/writing.js";

const edit = (s) => { const a = s.indexOf("|"); return { s: s.slice(0, a) + s.slice(a + 1), a, b: a }; };
const show = (e) => e && `${e.s.slice(0, e.a)}|${e.s.slice(e.a)}`;
const over = (s, word) => { const a = s.indexOf(word); return { s, a, b: a + word.length }; };

test("a new line goes on with the list, and an empty item ends it", () => {
  for (const [a, b] of [["- a|", "- a\n- |"], ["- [x] a|", "- [x] a\n- [ ] |"], ["> a|", "> a\n> |"], ["9. a|", "9. a\n10. |"], ["- |", "|"], ["- a\n  - |", "- a\n- |"], ["- |b", "- \n- |b"],
    ["1. a|\n2. b\n   - c\n3. d\n\n1. e", "1. a\n2. |\n3. b\n   - c\n4. d\n\n1. e"]]) assert.equal(show(returned(edit(a))), b, a);
  for (const s of ["a|", "|- a", "# a|"]) assert.equal(returned(edit(s)), null, s);
});
test("backspace takes a whole mark", () => {
  for (const [a, b] of [["- |a", "|a"], ["- [x] |a", "|a"], ["  - |a", "- |a"], ["12. |a", "|a"], ["## |a", "|a"], ["> |a", "|a"], ["> > |a", "> |a"], ["a **|** b", "a | b"], ["a `|`", "a |"],
    ["[Оля](murmur://person/a)| b", "Оля| b"], ["a\n![](/api/img?id=x)|\nb", "a\n|\nb"]]) assert.equal(show(erased(edit(a))), b, a);
  for (const s of ["a|", "- a|", "|- a", "a) b|", "f(x)|", "|"]) assert.equal(erased(edit(s)), null, s);
});
test("signs typed and addresses pasted over chosen words", () => {
  const e = over("a word b", "word");
  assert.deepEqual(typed(e, "*"), { s: "a *word* b", a: 3, b: 7 });
  assert.equal(typed(typed(e, "*"), "*").s, "a **word** b");
  assert.equal(typed(e, "x"), null);
  assert.equal(show(typed(edit("[]|"), " ")), "- [ ] |");
  assert.equal(typed(edit("a []|"), " "), null);
  assert.equal(pasted(e, " https://a.b/c \n").s, "a [word](https://a.b/c) b");
  for (const s of ["word", "https://a b", "ftp://a"]) assert.equal(pasted(e, s), null);
  assert.equal(pasted(edit("a |"), "https://a.b"), null);
});
test("marks go on and off", () => {
  assert.equal(wrapped(over("a word b", "word"), "**").s, "a **word** b");
  assert.equal(wrapped(over("a **word** b", "word"), "**").s, "a word b");
  assert.equal(wrapped(over("a **word** b", "word"), "*").s, "a ***word*** b");
  assert.equal(marked(edit("a|"), "- [ ] ").s, "- [ ] a");
  assert.equal(marked(edit("- [ ] a|"), "- [ ] ").s, "a");
  assert.equal(marked(edit("- a|"), "## ").s, "## a");
  assert.equal(show(indented(edit("- a|"), false)), "  - a|");
  assert.equal(show(indented(edit("  - a|"), true)), "- a|");
  assert.equal(indented(edit("a|"), false), null);
});
test("the cursor is never among hidden marks", () => {
  assert.equal(hiddenLead("- [ ] b"), 6);
  assert.equal(hiddenLead("---"), 0);
  assert.equal(settled("- [ ] b", 2, 2, 9), 8);
  assert.equal(settled("- [ ] b", 2, 7, 8), 1);
  assert.equal(settled("- b", 0, 1, 2), 2);
});
test("what there is to be seen", () => {
  assert.deepEqual(blocks("# A\n- [x] b\n> q\n```js\n# no\n```\n|a|\n|---|\n|b|\n\n---\nend").map((l) => l.kind), ["text", "text", "text", "code", "code", "code", "table", "text", "rule", "text"]);
  const all = "# A\n|a|\n|---|\n|b|\nend", last = blocks(all).at(-1);
  assert.equal(all.slice(last.from, last.to), "end");
  assert.deepEqual(inline("a **b *c*** `**d**` [e](f) g_h_i").map((m) => m.kind), ["strong", "em", "code", "link"]);
});
