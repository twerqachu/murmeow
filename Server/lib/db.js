import pg from "pg";

// Everything lives in a schema of its own, so the database may hold other things as well. Names are always written
// in full: behind a pooler (Neon, PgBouncer) a search_path does not last.
const SCHEMA = `
CREATE SCHEMA IF NOT EXISTS murmeow;
CREATE SEQUENCE IF NOT EXISTS murmeow.version;
CREATE TABLE IF NOT EXISTS murmeow.library (
  one BOOLEAN PRIMARY KEY DEFAULT TRUE CHECK (one),
  id UUID NOT NULL
);
-- "envelope" is what the app wrote, to the letter; the other columns are taken from it for lists, search and your own queries.
CREATE TABLE IF NOT EXISTS murmeow.recordings (
  id UUID PRIMARY KEY,
  version BIGINT NOT NULL,
  envelope TEXT NOT NULL,
  title TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL,
  duration DOUBLE PRECISION NOT NULL,
  source TEXT NOT NULL,
  favorite BOOLEAN NOT NULL,
  tldr TEXT NOT NULL,
  transcript TEXT NOT NULL,
  search TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS recordings_created ON murmeow.recordings (created_at DESC);
CREATE TABLE IF NOT EXISTS murmeow.deleted (
  id UUID PRIMARY KEY,
  at DOUBLE PRECISION NOT NULL
);
-- The version that lost when two devices changed the same recording.
CREATE TABLE IF NOT EXISTS murmeow.conflicts (
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  recording UUID NOT NULL,
  at TIMESTAMPTZ NOT NULL DEFAULT now(),
  envelope TEXT NOT NULL
);
-- Notebooks, reminders and the like, as the app wrote them.
CREATE TABLE IF NOT EXISTS murmeow.papers (
  shelf TEXT NOT NULL,
  key TEXT NOT NULL,
  version BIGINT NOT NULL,
  paper TEXT NOT NULL,
  PRIMARY KEY (shelf, key)
);
CREATE TABLE IF NOT EXISTS murmeow.files (
  recording UUID NOT NULL,
  kind TEXT NOT NULL CHECK (kind IN ('audio', 'picture')),
  hash TEXT NOT NULL,
  size BIGINT NOT NULL,
  PRIMARY KEY (recording, kind)
);
CREATE INDEX IF NOT EXISTS files_hash ON murmeow.files (hash);
CREATE TABLE IF NOT EXISTS murmeow.file_parts (
  hash TEXT NOT NULL,
  n INTEGER NOT NULL,
  data BYTEA NOT NULL,
  at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (hash, n)
);
-- Pictures in notes, as the app sent them. Those of locked notes are sealed there.
CREATE TABLE IF NOT EXISTS murmeow.note_pictures (
  id UUID PRIMARY KEY,
  data BYTEA NOT NULL
);
-- What a device signs in with. The token itself is kept nowhere here, see auth.js.
CREATE TABLE IF NOT EXISTS murmeow.tokens (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  name TEXT NOT NULL,
  rights TEXT NOT NULL CHECK (rights IN ('full', 'read')),
  hash TEXT NOT NULL UNIQUE,
  created TIMESTAMPTZ NOT NULL DEFAULT now(),
  used TIMESTAMPTZ
);
-- Browsers that are signed in. Only the hash of the cookie is kept, see auth.js.
CREATE TABLE IF NOT EXISTS murmeow.sessions (
  hash TEXT PRIMARY KEY,
  expires TIMESTAMPTZ NOT NULL
);
-- What the user opened to others by a link. "data" is sealed with a key that is only in the link, after the #.
CREATE TABLE IF NOT EXISTS murmeow.shares (
  id UUID PRIMARY KEY,
  data BYTEA NOT NULL,
  proof TEXT,
  created TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires TIMESTAMPTZ,
  most INTEGER,
  views INTEGER NOT NULL DEFAULT 0,
  wrong INTEGER NOT NULL DEFAULT 0
);
`;

let pool, ready;

export async function db() {
  if (!pool) {
    const url = process.env.DATABASE_URL_POOLED || process.env.DATABASE_URL || process.env.POSTGRES_URL;
    if (!url && !process.env.PGHOST) throw Object.assign(new Error("DATABASE_URL is not set"), { status: 503 });
    pool = new pg.Pool({ ...(url ? { connectionString: url } : {}), max: 5, connectionTimeoutMillis: 10000 });
    pool.on("error", (e) => console.error("database:", e.message));
  }
  ready ??= make().catch((e) => { ready = undefined; throw e; });
  await ready;
  return pool;
}

async function make() {
  await tx(async (c) => {
    // Two copies of the server that start together must not build the same table twice.
    await c.query("SELECT pg_advisory_xact_lock(7236481)");
    await c.query(SCHEMA);
    await c.query("INSERT INTO murmeow.library (id) VALUES (gen_random_uuid()) ON CONFLICT DO NOTHING");
  }, pool);
}

/** All or nothing. */
export async function tx(work, p) {
  const c = await (p ?? (await db())).connect();
  try {
    await c.query("BEGIN");
    const out = await work(c);
    await c.query("COMMIT");
    return out;
  } catch (e) {
    await c.query("ROLLBACK").catch(() => {});
    throw e;
  } finally {
    c.release();
  }
}

export async function close() {
  await pool?.end();
  pool = ready = undefined;
}
