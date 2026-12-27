import { el, t } from "./dom.js";
import { markdown } from "./markdown.js";

/** The key comes after the "#", so it was never sent to the server; the note is opened here. See NoteShare.swift. */
const enc = new TextEncoder();
const bytes = (b64) => Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
const from = () => {
  const m = /^#([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})\.([A-Za-z0-9_-]{22})$/.exec(location.hash);
  return m && { id: m[1], secret: bytes(m[2].replaceAll("-", "+").replaceAll("_", "/") + "==") };
};

export async function unseal(data, { id, secret }) {
  const key = await crypto.subtle.deriveKey({ name: "HKDF", hash: "SHA-256", salt: enc.encode(id), info: enc.encode("murmeow-share-1") },
    await crypto.subtle.importKey("raw", secret, "HKDF", false, ["deriveKey"]), { name: "AES-GCM", length: 256 }, false, ["decrypt"]);
  const open = await crypto.subtle.decrypt({ name: "AES-GCM", iv: data.subarray(0, 12), additionalData: enc.encode(`murmeow.share.1|${id}`) }, key, data.subarray(12));
  return JSON.parse(new TextDecoder().decode(open));
}

export async function prove(password, { id, secret }) {
  const bits = await crypto.subtle.deriveBits({ name: "HKDF", hash: "SHA-256", salt: secret, info: enc.encode(`murmeow-share-password-1|${id}`) },
    await crypto.subtle.importKey("raw", enc.encode(password.normalize("NFC")), "HKDF", false, ["deriveBits"]), 256);
  return [...new Uint8Array(bits)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function gate(link, asks) {
  const trouble = el("p", { class: "quiet", role: "alert" });
  const word = asks ? el("input", { type: "password", autocomplete: "off", required: true, placeholder: t("Password", "Пароль"), "aria-label": t("Password", "Пароль") }) : null;
  const button = el("button", { class: "pill" }, t("Open", "Открыть"));
  document.body.replaceChildren(el("main", { class: "gate" }, el("form", {
    onsubmit: async (e) => {
      e.preventDefault();
      button.disabled = true;
      trouble.textContent = "";
      try { await open(link, word?.value); } catch (x) { trouble.textContent = x.message; }
      button.disabled = false;
    },
  }, el("img", { src: "/icon.svg", alt: "" }), el("h1", {}, t("A note for you", "Вам открыли заметку")),
    el("p", { class: "quiet" }, asks ? t("It has a password. Ask the one who sent the link.", "Она с паролем. Спросите его у того, кто прислал ссылку.") : t("It may open only a few times, so open it when you are ready to read.", "Она может открываться лишь несколько раз, поэтому открывайте, когда готовы читать.")),
    word, button, trouble)));
  (word ?? button).focus();
}

async function open(link, password) {
  let r;
  try {
    r = await fetch(`/api/open?id=${link.id}`, { method: "POST", body: JSON.stringify(password ? { proof: await prove(password, link) } : {}) });
  } catch { throw new Error(t("No connection to the server", "Нет связи с сервером")); }
  const v = await r.json().catch(() => ({}));
  if (r.status === 403 && v.error === "password") return gate(link, true);
  if (r.status === 403) throw new Error(t("Wrong password. After many wrong ones the link closes.", "Пароль не подошёл. После многих ошибок ссылка закроется."));
  if (r.status === 404) return gone();
  if (!r.ok) throw new Error(t("Something went wrong on the server", "На сервере что-то сломалось"));
  let p;
  try { p = await unseal(bytes(v.data), link); } catch { throw new Error(t("The link is damaged. Copy it whole.", "Ссылка повреждена. Скопируйте её целиком.")); }
  show(p);
}

function message(title, text) {
  document.body.replaceChildren(el("main", { class: "gate" }, el("form", {}, el("img", { src: "/icon.svg", alt: "" }), el("h1", {}, title), el("p", { class: "quiet" }, text))));
}
const gone = () => message(t("This link no longer works", "Ссылка больше не работает"), t("It was closed, has expired or was opened as often as allowed.", "Её закрыли, истёк срок или закончились открытия."));

function show(p) {
  const pages = [p.note, ...p.linked];
  document.title = p.note.title;
  document.body.replaceChildren(el("main", {}, pages.map((n, i) => {
    const pictures = new Map(Object.entries(n.pictures ?? {}).map(([k, v]) => [k, URL.createObjectURL(new Blob([bytes(v)], { type: "image/jpeg" }))]));
    return el("article", { class: "sheet", id: `n${i}` }, el("h1", {}, n.title), markdown(n.body, {
      picture: (id) => pictures.get(id),
      link: (name) => { const to = pages.findIndex((x) => x.title.trim().toLowerCase() === name.toLowerCase()); return to < 0 || to === i ? null : `#n${to}`; },
    }));
  })));
  scrollTo(0, 0);
}

function start() {
  const link = from();
  if (!link) return message(t("The link is not whole", "Ссылка не целая"), t("Copy it again, together with everything after the #.", "Скопируйте её ещё раз, вместе со всем, что после #."));
  // Browsers do the arithmetic only on pages that came over https.
  if (!crypto.subtle) return message(t("https is needed", "Нужен https"), t("This server is open without https, so the browser cannot open the note.", "Сервер открыт без https, и браузер не может расшифровать заметку."));
  gate(link, false);
}
// The app's own links "#n1" on an open note are left to the browser.
addEventListener("hashchange", () => { if (!/^#n\d+$/.test(location.hash)) start(); });
start();
