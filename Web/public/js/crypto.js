// Taken over from Pumice as it is: both must read what the other has encrypted.

export function b64urlToBuf(str) {
  const padded = String(str || "").replace(/-/g, "+").replace(/_/g, "/");
  const pad = "=".repeat((4 - (padded.length % 4)) % 4);
  const bin = atob(padded + pad);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out.buffer;
}

export function bufToB64url(buf) {
  const bytes = buf instanceof Uint8Array ? buf : new Uint8Array(buf);
  let bin = "";
  for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export const ENC_PREFIX = "pumice:enc:v1:";
export const ENC_LINK_PREFIX = "pumice:enc:link:v1:";
export const PRF_SALT = new TextEncoder().encode("pumice-e2ee-v1");
export const VAULT_TTL_MS = 24 * 60 * 60 * 1000;

const VAULT_IDB_NAME = "pumice_device_vault_v1";
const VAULT_IDB_STORE = "vault";

export function isEncryptedContent(str) {
  return typeof str === "string" && str.startsWith("pumice:enc:");
}

export function getUrlLinkKeyB64() {
  const hash = (window.location.hash || "").replace(/^#/, "");
  if (!hash) return "";
  const params = new URLSearchParams(hash);
  return (params.get("k") || "").trim();
}

function openVaultIdb() {
  return new Promise((resolve, reject) => {
    if (typeof indexedDB === "undefined") {
      reject(new Error("IndexedDB unavailable"));
      return;
    }
    const req = indexedDB.open(VAULT_IDB_NAME, 1);
    req.onupgradeneeded = () => {
      const db = req.result;
      if (!db.objectStoreNames.contains(VAULT_IDB_STORE)) {
        db.createObjectStore(VAULT_IDB_STORE);
      }
    };
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error || new Error("IndexedDB open failed"));
  });
}

export async function cacheDeviceVaultKey(key) {
  if (!key) return 0;
  const expiresAt = Date.now() + VAULT_TTL_MS;
  try {
    const db = await openVaultIdb();
    await new Promise((resolve, reject) => {
      const tx = db.transaction(VAULT_IDB_STORE, "readwrite");
      tx.objectStore(VAULT_IDB_STORE).put({ key, expiresAt }, "session");
      tx.oncomplete = () => resolve();
      tx.onerror = () => reject(tx.error);
    });
    db.close();
  } catch {
    // Fallback to in-memory
  }
  return expiresAt;
}

export async function restoreDeviceVaultKey() {
  try {
    const db = await openVaultIdb();
    const record = await new Promise((resolve, reject) => {
      const tx = db.transaction(VAULT_IDB_STORE, "readonly");
      const req = tx.objectStore(VAULT_IDB_STORE).get("session");
      req.onsuccess = () => resolve(req.result || null);
      req.onerror = () => reject(req.error);
    });
    db.close();
    if (!record || !record.key || !record.expiresAt || record.expiresAt <= Date.now()) {
      if (record) await clearDeviceVaultKey();
      return null;
    }
    return record;
  } catch {
    return null;
  }
}

export async function clearDeviceVaultKey() {
  try {
    const db = await openVaultIdb();
    await new Promise((resolve) => {
      const tx = db.transaction(VAULT_IDB_STORE, "readwrite");
      tx.objectStore(VAULT_IDB_STORE).delete("session");
      tx.oncomplete = () => resolve();
      tx.onerror = () => resolve();
    });
    db.close();
  } catch {
    // Ignore
  }
}

export async function deriveKekFromPrf(prfRaw) {
  const baseKey = await crypto.subtle.importKey("raw", prfRaw, "HKDF", false, ["deriveKey"]);
  return crypto.subtle.deriveKey(
    {
      name: "HKDF",
      hash: "SHA-256",
      salt: PRF_SALT,
      info: new TextEncoder().encode("pumice-kek-v1"),
    },
    baseKey,
    { name: "AES-GCM", length: 256 },
    false,
    ["wrapKey", "unwrapKey"]
  );
}

export async function generateMasterKey() {
  return crypto.subtle.generateKey({ name: "AES-GCM", length: 256 }, true, [
    "encrypt",
    "decrypt",
    "wrapKey",
    "unwrapKey",
  ]);
}

export async function wrapMasterKey(masterKey, kek) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const wrapped = await crypto.subtle.wrapKey("raw", masterKey, kek, { name: "AES-GCM", iv });
  return JSON.stringify({ v: 1, iv: bufToB64url(iv), ct: bufToB64url(wrapped) });
}

export async function unwrapMasterKey(wrappedJson, kek) {
  const parsed = JSON.parse(wrappedJson);
  const iv = new Uint8Array(b64urlToBuf(parsed.iv));
  const ct = b64urlToBuf(parsed.ct);
  return crypto.subtle.unwrapKey(
    "raw",
    ct,
    kek,
    { name: "AES-GCM", iv },
    { name: "AES-GCM", length: 256 },
    true,
    ["encrypt", "decrypt", "wrapKey", "unwrapKey"]
  );
}

export async function importRawAesKey(b64) {
  const raw = b64urlToBuf(b64);
  return crypto.subtle.importKey("raw", raw, { name: "AES-GCM", length: 256 }, true, [
    "encrypt",
    "decrypt",
  ]);
}

export async function exportRawAesKey(key) {
  const raw = await crypto.subtle.exportKey("raw", key);
  return bufToB64url(raw);
}

export async function encryptContent(plaintext, masterKey) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const data = new TextEncoder().encode(plaintext);
  const ct = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, masterKey, data);
  return `${ENC_PREFIX}${bufToB64url(iv)}:${bufToB64url(ct)}`;
}

export async function decryptContent(envelope, masterKey) {
  const rest = envelope.slice(ENC_PREFIX.length);
  const sep = rest.indexOf(":");
  if (sep === -1) throw new Error("Corrupted ciphertext");
  const iv = new Uint8Array(b64urlToBuf(rest.slice(0, sep)));
  const ct = b64urlToBuf(rest.slice(sep + 1));
  const plain = await crypto.subtle.decrypt({ name: "AES-GCM", iv }, masterKey, ct);
  return new TextDecoder().decode(plain);
}

export async function encryptLinkContent(plaintext, masterKey, existingLinkKey = null) {
  const linkKey = existingLinkKey || (await generateMasterKey());
  const linkKeyB64 = await exportRawAesKey(linkKey);
  const wIv = crypto.getRandomValues(new Uint8Array(12));
  const wCt = await crypto.subtle.wrapKey("raw", linkKey, masterKey, { name: "AES-GCM", iv: wIv });
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const data = new TextEncoder().encode(plaintext);
  const ct = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, linkKey, data);
  const envelope = `${ENC_LINK_PREFIX}${bufToB64url(wIv)}.${bufToB64url(wCt)}:${bufToB64url(iv)}:${bufToB64url(ct)}`;
  return { envelope, linkKey, linkKeyB64 };
}

export async function unwrapLinkKeyFromEnvelope(envelope, masterKey) {
  if (!envelope || !envelope.startsWith(ENC_LINK_PREFIX) || !masterKey) return null;
  const parts = envelope.slice(ENC_LINK_PREFIX.length).split(":");
  if (parts.length !== 3) return null;
  const dot = parts[0].indexOf(".");
  if (dot === -1) return null;
  const wIv = new Uint8Array(b64urlToBuf(parts[0].slice(0, dot)));
  const wCt = b64urlToBuf(parts[0].slice(dot + 1));
  const lk = await crypto.subtle.unwrapKey(
    "raw",
    wCt,
    masterKey,
    { name: "AES-GCM", iv: wIv },
    { name: "AES-GCM", length: 256 },
    true,
    ["encrypt", "decrypt"]
  );
  const linkKeyB64 = await exportRawAesKey(lk);
  return { linkKey: lk, linkKeyB64 };
}

export async function decryptEnvelope(envelope, vaultKey) {
  if (envelope.startsWith(ENC_LINK_PREFIX)) {
    const rest = envelope.slice(ENC_LINK_PREFIX.length);
    const parts = rest.split(":");
    if (parts.length !== 3) throw new Error("Corrupted link ciphertext");
    const [wrappedPart, ivB64, ctB64] = parts;
    const iv = new Uint8Array(b64urlToBuf(ivB64));
    const ct = b64urlToBuf(ctB64);

    const urlK = getUrlLinkKeyB64();
    if (urlK) {
      try {
        const lk = await importRawAesKey(urlK);
        const plain = await crypto.subtle.decrypt({ name: "AES-GCM", iv }, lk, ct);
        return { plaintext: new TextDecoder().decode(plain), linkKey: lk, linkKeyB64: urlK };
      } catch {
        // Fall through to vaultKey
      }
    }

    if (!vaultKey) {
      const err = new Error("LOCKED");
      err.code = "LOCKED";
      throw err;
    }
    const dot = wrappedPart.indexOf(".");
    if (dot === -1) throw new Error("Corrupted wrapped link key");
    const wIv = new Uint8Array(b64urlToBuf(wrappedPart.slice(0, dot)));
    const wCt = b64urlToBuf(wrappedPart.slice(dot + 1));
    const lk = await crypto.subtle.unwrapKey(
      "raw",
      wCt,
      vaultKey,
      { name: "AES-GCM", iv: wIv },
      { name: "AES-GCM", length: 256 },
      true,
      ["encrypt", "decrypt"]
    );
    const plain = await crypto.subtle.decrypt({ name: "AES-GCM", iv }, lk, ct);
    const linkKeyB64 = await exportRawAesKey(lk);
    return { plaintext: new TextDecoder().decode(plain), linkKey: lk, linkKeyB64 };
  }

  if (!vaultKey) {
    const err = new Error("LOCKED");
    err.code = "LOCKED";
    throw err;
  }
  const plaintext = await decryptContent(envelope, vaultKey);
  return { plaintext, linkKey: null, linkKeyB64: null };
}
