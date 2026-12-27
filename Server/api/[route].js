// Vercel: one function answers everything under /api. Elsewhere `server.js` does.
export { default } from "../lib/api.js";
export const config = { api: { bodyParser: false } };
