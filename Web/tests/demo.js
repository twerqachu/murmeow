// Fills a throwaway database with the made-up library of Common/Docs/Demo: DEMO_DATABASE_URL=postgres://localhost:5599/demo node tests/demo.js
// It EMPTIES that database first. The pictures of the web in the readme are made of it.
import crypto from "node:crypto";
import fs from "node:fs";
import pg from "pg";

const url = process.env.DEMO_DATABASE_URL;
if (!url || !["localhost", "127.0.0.1"].includes(new URL(url).hostname)) throw new Error("DEMO_DATABASE_URL has to be a database on this computer: it is emptied");
const read = (f) => fs.readFileSync(new URL(`../../Common/Docs/${f}`, import.meta.url), "utf8");
const demo = JSON.parse(read("Demo/demo.json")), art = JSON.parse(read("Demo/art.json"));
const now = Date.now() / 1000, day = 86400, since2001 = (t) => t - 978307200;

const c = new pg.Client({ connectionString: url });
await c.connect();
await c.query("DROP SCHEMA IF EXISTS murmeow CASCADE; DROP SCHEMA public CASCADE; CREATE SCHEMA public");
await c.query(read("schema.sql"));
const paper = (shelf, key, value) => c.query("INSERT INTO murmeow.papers VALUES ($1, $2, nextval('murmeow.version'), $3)", [shelf, key, JSON.stringify({ version: 1, modified: 1, value: Buffer.from(JSON.stringify(value)).toString("base64") })]);

for (const r of demo.recordings) {
  let at = 0;
  const said = r.said.map(([who, text]) => { const l = { start: at, text, ...(who && { who }) }; at += text.length / 15 + 0.6; return l; });
  await paper("Recording texts", r.id, {
    id: r.id, title: r.title, created: since2001(now - r.days * day), duration: at, source: "recorded", isFavorite: !!r.favorite, short: r.short, summary: r.summary,
    tasks: r.tasks.map(([text, done]) => ({ text, done })), promises: r.promises.map(({ days, ...p }) => ({ ...p, due: since2001(now + days * day), done: false })),
    moments: r.moments.map(([time, text]) => ({ time, text })), tags: r.tags, squares: art[r.scene], said,
  });
}
for (const b of demo.notebooks) {
  const id = crypto.randomUUID().toUpperCase();
  await paper("Notebooks", id, { id, name: b.name, isLife: false, created: since2001(now), entries: b.recordings.map((i) => ({ recording: demo.recordings[i].id, added: since2001(now) })), cover: { seed: 1, subject: b.subject, drawn: art[b.subject], isChosen: true } });
  for (const i of b.notes) await c.query("INSERT INTO documents (id, content, share_mode, updated_at) VALUES ($1, $2, 'private_plain', to_timestamp($3))", [`${b.name}/${demo.notes[i].title}.md`, demo.notes[i].body, now - demo.notes[i].days * day]);
}
await c.end();
console.log("The demo library is in", new URL(url).pathname.slice(1));
