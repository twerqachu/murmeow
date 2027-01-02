// Both pages have a reader of Markdown of their own with the same rules for what is inside a line.
import assert from "node:assert/strict";
import { test } from "node:test";

class Node { constructor(tag) { this.tag = tag; this.dataset = {}; this.kids = []; } append(...k) { this.kids.push(...k); } setAttribute() {} addEventListener() {} }
globalThis.document = { createElement: (t) => new Node(t), documentElement: {} };
const show = (n) => (typeof n === "string" ? n : `<${n.tag}>${n.kids.map(show).join("")}</${n.tag}>`);

for (const [name, path] of [["Web", "../public/js/markdown.js"], ["Server", "../../Server/public/markdown.js"]]) {
  const { markdown } = await import(path);
  const line = (s) => show(markdown(s, { link: (n, text) => (name === "Web" ? new Node("i") : null) }).kids[0]);

  test(`${name}: marks inside a line`, () => {
    for (const [a, b] of [["a **b *c* d** e", "a <strong>b <em>c</em> d</strong> e"], ["`x` ~~y~~ ==z==", "<code>x</code> <s>y</s> <mark>z</mark>"], ["`**a**` **b**", "<code>**a**</code> <strong>b</strong>"],
      ["see [a](https://b.c/d) and https://e.f.", "see <a>a</a> and <a>https://e.f</a>."], ["[a](javascript:x)", "[a](javascript:x)"], ["[a [b](https://c.d)", "[a <a>b</a>"], ["**a", "**a"], ["a*b", "a*b"],
      ["**a** **b** *c* **d**", "<strong>a</strong> <strong>b</strong> <em>c</em> <strong>d</strong>"]]) assert.equal(line(a), `<p>${b}</p>`, a);
  });

  test(`${name}: a line made to be slow is not`, () => {
    for (const s of ["`a`[", "[", "[[", "[[a|", "[a](https://b", "**a", "*a", "==a ~~b ", "`a` **", "http://", "!["]) {
      const from = performance.now();
      markdown(s.repeat(20000 / s.length));
      assert.ok(performance.now() - from < 1000, `${s}: ${performance.now() - from} ms`);
    }
  });
}
