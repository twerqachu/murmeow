-- The part of the shared database that the web version uses, as Pumice (api/_auth.js, api/img.js) and the app (NeonPlace.swift) make it.
-- For reading and for the tests in Web/. Never run it on the real one: DATABASE.md says who makes what.
CREATE TABLE public.documents (id TEXT PRIMARY KEY, content TEXT NOT NULL, is_public BOOLEAN NOT NULL DEFAULT FALSE, share_mode TEXT NOT NULL DEFAULT 'private', share_token TEXT, updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  agent_readable BOOLEAN NOT NULL DEFAULT FALSE, embedding TEXT, CONSTRAINT documents_non_public_e2ee_chk CHECK (share_mode IN ('public', 'private_plain') OR content LIKE 'pumice:enc:%'));
CREATE TABLE public.document_versions (id BIGSERIAL PRIMARY KEY, doc_id TEXT NOT NULL, content TEXT NOT NULL, share_mode TEXT NOT NULL DEFAULT 'private', created_at TIMESTAMPTZ NOT NULL DEFAULT now());
CREATE TABLE public.passkeys (id TEXT PRIMARY KEY, public_key_spki TEXT NOT NULL, sign_count INTEGER NOT NULL DEFAULT 0, label TEXT NOT NULL DEFAULT 'Passkey', wrapped_key TEXT, created_at TIMESTAMPTZ NOT NULL DEFAULT now());
CREATE TABLE public.auth_challenges (challenge TEXT PRIMARY KEY, kind TEXT NOT NULL, expires_at TIMESTAMPTZ NOT NULL);
CREATE TABLE public.sessions (token_hash TEXT PRIMARY KEY, expires_at TIMESTAMPTZ NOT NULL, created_at TIMESTAMPTZ NOT NULL DEFAULT now());
CREATE TABLE public.images (id TEXT PRIMARY KEY, mime TEXT NOT NULL, data BYTEA NOT NULL, doc_id TEXT NOT NULL DEFAULT '', created_at TIMESTAMPTZ NOT NULL DEFAULT now());
CREATE SCHEMA murmeow;
CREATE SEQUENCE murmeow.version;
CREATE TABLE murmeow.papers (shelf TEXT NOT NULL, key TEXT NOT NULL, version BIGINT NOT NULL, paper TEXT NOT NULL, PRIMARY KEY (shelf, key));
CREATE TABLE murmeow.documents (note UUID PRIMARY KEY, doc TEXT NOT NULL UNIQUE, print TEXT NOT NULL);
