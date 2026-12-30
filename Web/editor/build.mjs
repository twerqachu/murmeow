// `npm run editor` puts CodeMirror, as far as the editor needs it, into one file of the page. The file is kept in the repository:
// the page itself needs no build, and nothing is fetched from elsewhere.
import fs from "node:fs";
import { build } from "esbuild";

const out = new URL("../public/js/vendor/codemirror.js", import.meta.url).pathname;
const { devDependencies: v } = JSON.parse(fs.readFileSync(new URL("../package.json", import.meta.url), "utf8"));
/** Its styles go in as sheets, as they do in a shadow root: the page's Content-Security-Policy lets no <style> in. */
const sheets = { name: "sheets", setup(b) {
  b.onLoad({ filter: /style-mod\.js$/ }, async ({ path }) => {
    const s = await fs.promises.readFile(path, "utf8"), was = "if (!root.head && root.adoptedStyleSheets";
    if (!s.includes(was)) throw new Error("style-mod has changed: see how it adds its styles");
    return { contents: s.replace(was, "if (root.adoptedStyleSheets"), loader: "js" };
  });
} };
await build({ entryPoints: [new URL("codemirror.js", import.meta.url).pathname], outfile: out, bundle: true, minify: true, format: "esm", target: "es2022", legalComments: "none", plugins: [sheets],
  banner: { js: `// CodeMirror (https://codemirror.net), MIT licence, (c) Marijn Haverbeke and others. state ${v["@codemirror/state"]}, view ${v["@codemirror/view"]}, commands ${v["@codemirror/commands"]}. Made by editor/build.mjs.` } });
console.log(Math.round(fs.statSync(out).size / 1024), "KB");
