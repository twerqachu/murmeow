// Notes locked in the apps, opened here in the browser: see NoteVault.swift, whose formats these are, and Common/Docs/PROTOCOL.md.

const bytes = (s) => new TextEncoder().encode(s);
export const from64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
export const to64 = (b) => btoa(Array.from(new Uint8Array(b), (n) => String.fromCharCode(n)).join(""));
const importKey = (raw) => crypto.subtle.importKey("raw", raw, "AES-GCM", true, ["encrypt", "decrypt"]);

/** As CryptoKit's `combined`: 12 bytes of nonce, the words, 16 bytes of tag. */
async function openBox(box, key, label) {
  return new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv: box.slice(0, 12), ...(label && { additionalData: bytes(label) }) }, key, box.slice(12)));
}
async function sealBox(data, key, label) {
  const iv = crypto.getRandomValues(new Uint8Array(12)), sealed = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: bytes(label) }, key, data));
  return new Uint8Array([...iv, ...sealed]);
}

/** As it may be typed: small letters, spaces, O for 0. */
export function tidy(code) {
  const s = code.toUpperCase().replace(/[-–—\s]/g, "").replaceAll("O", "0").replace(/[IL]/g, "1");
  return /^[0-9A-HJKMNP-TV-Z]{32}$/.test(s) ? s : null;
}
/** The key of a vault by its recovery code; nothing when the code belongs to another one. */
export async function byCode(vault, code) {
  const c = tidy(code);
  if (!c) return null;
  const base = await crypto.subtle.importKey("raw", bytes(c), "HKDF", false, ["deriveKey"]);
  const k = await crypto.subtle.deriveKey({ name: "HKDF", hash: "SHA-256", salt: bytes(vault.id), info: bytes("murmeow-notes-recovery-1") }, base, { name: "AES-GCM", length: 256 }, false, ["decrypt"]);
  try { return await importKey(await openBox(from64(vault.wrapped), k)); } catch { return null; }
}

/** The key of the vault under the Passkey's key, and the Passkey's key under that of the vault. */
export async function link(id, key, master) {
  const raw = (k) => crypto.subtle.exportKey("raw", k);
  return { id, key: to64(await sealBox(await raw(key), master, `murmeow.passkey.1|${id}`)), master: to64(await sealBox(await raw(master), key, `murmeow.master.1|${id}`)) };
}
export const byPasskey = async (vault, master) => { try { return await importKey(await openBox(from64(vault.link.key), master, `murmeow.passkey.1|${vault.id}`)); } catch { return null; } };
/** The Passkey's key, to be used as `unwrapMasterKey` gives it. */
export async function masterOf(vault, key) {
  const raw = await openBox(from64(vault.link.master), key, `murmeow.master.1|${vault.id}`);
  return crypto.subtle.importKey("raw", raw, { name: "AES-GCM", length: 256 }, true, ["encrypt", "decrypt", "wrapKey", "unwrapKey"]);
}

export async function openNote(n, key) {
  const { title = "", body = "", pictureKeys = {} } = JSON.parse(new TextDecoder().decode(await openBox(from64(n.sealed), key, `murmeow.note.1|${n.vault}|${n.of}`)));
  return { ...n, title, body, pictureKeys };
}
export async function openPicture(data, id, key) {
  const box = from64(data);
  return new Blob([key ? await openBox(box, await importKey(from64(key)), `murmeow.picture.1|${id.toUpperCase()}`) : box], { type: "image/jpeg" });
}

/** "Label: value" in a locked note, see `NoteField`: secrets are covered until asked for. */
export function field(s) {
  const m = /^([^:[\]`*]{1,40}):(?:\s+(.*))?\s*$/.exec(s), label = m?.[1].trim(), value = (m?.[2] ?? "").trim();
  if (!label || !value) return null;
  const digits = value.replace(/\D/g, "");
  const sum = [...digits].reverse().reduce((a, d, i) => { const v = i % 2 ? d * 2 : +d; return a + (v > 9 ? v - 9 : v); }, 0);
  const isCard = /^[\d -]+$/.test(value) && digits.length > 11 && digits.length < 20 && sum % 10 === 0;
  const isSecret = isCard || ["cvv", "cvc", "pin", "пин", "парол", "passw", "код", "code", "ключ", "key", "secret", "секрет", "token", "токен"].some((w) => label.toLowerCase().includes(w));
  return { label, isSecret, covered: isCard ? `•••• ${digits.slice(-4)}` : "••••••", shown: isCard ? digits.match(/.{1,4}/g).join(" ") : value, copied: isCard ? digits : value };
}
