import fs from "node:fs";
import http from "node:http";
import path from "node:path";
import api from "./lib/api.js";
import { checkSetup } from "./lib/auth.js";
import { close, db } from "./lib/db.js";

for (const f of [".env.local", ".env"]) if (fs.existsSync(new URL(f, import.meta.url))) process.loadEnvFile(new URL(f, import.meta.url));

// Read once: nothing outside this list can be asked for.
const TYPES = { ".html": "text/html; charset=utf-8", ".css": "text/css; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".svg": "image/svg+xml" };
const dir = new URL("public/", import.meta.url);
const pages = Object.fromEntries(fs.readdirSync(dir).filter((f) => TYPES[path.extname(f)]).map((f) => [`/${f}`, { type: TYPES[path.extname(f)], data: fs.readFileSync(new URL(f, dir)) }]));
pages["/"] = pages["/index.html"];

const server = http.createServer(async (req, res) => {
  // "GET //" is no address, and an error thrown here would end the whole server.
  let pathname;
  try { ({ pathname } = new URL(req.url, "http://localhost")); } catch { res.statusCode = 400; return res.end("Bad address"); }
  res.setHeader("X-Content-Type-Options", "nosniff");
  res.setHeader("Referrer-Policy", "no-referrer");
  res.setHeader("Content-Security-Policy", "default-src 'self'; img-src 'self' blob:; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'");
  if (pathname.startsWith("/api/")) return api(req, res);
  const page = Object.hasOwn(pages, pathname) && ["GET", "HEAD"].includes(req.method) ? pages[pathname] : null;
  res.statusCode = page ? 200 : 404;
  res.setHeader("Content-Type", page?.type ?? "text/plain");
  res.setHeader("Cache-Control", "no-cache");
  res.end(req.method === "HEAD" ? undefined : page?.data ?? "Not found");
});

try {
  checkSetup();
  await db();
} catch (e) {
  console.error("Murmeow cannot start:", e.message || e.code);
  process.exit(1);
}
const port = Number(process.env.PORT || 8080);
server.listen(port, () => console.log(`Murmeow is at http://localhost:${port}`));
for (const s of ["SIGTERM", "SIGINT"]) process.on(s, () => { server.close(() => close().then(() => process.exit(0))); server.closeIdleConnections(); setTimeout(() => process.exit(0), 5000).unref(); });
