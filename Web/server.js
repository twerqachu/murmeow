// The page and the functions on one's own computer; Vercel serves `public` and `api` by itself.
import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import { fileURLToPath } from "node:url";

for (const f of [".env.local", ".env"]) if (fs.existsSync(new URL(f, import.meta.url))) process.loadEnvFile(new URL(f, import.meta.url));

const root = fileURLToPath(new URL("public/", import.meta.url));
const { headers } = JSON.parse(fs.readFileSync(new URL("vercel.json", import.meta.url), "utf8")).headers[0];
const TYPES = { ".html": "text/html", ".css": "text/css", ".js": "text/javascript", ".svg": "image/svg+xml", ".webmanifest": "application/manifest+json" };
const api = {};
for (const n of ["auth", "doc", "img", "locks", "recordings", "shelves"]) api[`/api/${n}`] = (await import(`./api/${n}.js`)).default;

const server = http.createServer((req, res) => {
  const pathname = req.url.split("?")[0];
  for (const h of headers) if (h.key !== "Strict-Transport-Security") res.setHeader(h.key, h.value);
  if (Object.hasOwn(api, pathname)) return api[pathname](req, res);
  let name = "";
  try { name = decodeURIComponent(pathname).replaceAll("\0", ""); } catch { /* not found below */ }
  const file = path.join(root, name === "/" ? "index.html" : name);
  if (!file.startsWith(root) || !TYPES[path.extname(file)] || !fs.existsSync(file)) { res.statusCode = 404; return res.end("Not found"); }
  res.setHeader("Content-Type", `${TYPES[path.extname(file)]}; charset=utf-8`);
  res.setHeader("Cache-Control", "no-cache");
  fs.createReadStream(file).pipe(res);
});
const port = Number(process.env.PORT || 3000);
server.listen(port, "127.0.0.1", () => console.log(`Murmeow is at http://localhost:${port}`));
