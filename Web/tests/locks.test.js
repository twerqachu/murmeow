import assert from "node:assert/strict";
import { test } from "node:test";
import * as C from "../public/js/crypto.js";
import * as locks from "../public/js/locks.js";

// Sealed by the app itself (NoteVault.swift).
const APP = {"code": "0123-4567-89AB-CDEF-GHJK-MNPQ-RSTV-WXYZ", "note": "0A1B2C3D-4E5F-4061-8273-8495A6B7C8D9", "picture": "11111111-2222-4333-8444-555555555555", "sealed": "5vfEFDW99faCEWSDidhkRWHxOQH/qkE3evK0hSzZFUCbnusyk33pb3NblZpVOshdZFtVW57E06ygIYNfmJP+RobQU7W/gl1Qaht9lcDdHU5l4ZPxHeqbWCF+UoN/e7IPPgQUasx6UZuvMYNukzyCAYFOx3cpBfRT6ozg1/cEuTw4tvT5uusYgOXvrQ9WalmkmXzJ+1s9ma/2ssHDxSnMi5hBgJlRL8hx2CoZotFOezX3TW8jn8snZofQLmSi1tJS5o2aGGiK1gLXBz2QPlW+L+68Gera1jWHmRMg31zju7zhUnwl16Y2h3Ufkh/CWJmv6Dwp9/W3ECz8OKqWgEvLHMsU+SJys9b9Pa0bMqDY", "sealedPicture": "y7jo2Rz7nkxA4PLKR412RqIdcuIvzbyyQwDOdWPhkI4=", "vault": "5B1C0E6A-0F3D-4C55-9A53-1D2E3F405162", "wrapped": "CsNNmOcPRkyadsLs7n+Z85MWO6Q9m1Q2DAv4HZJqhlLS9QWLZ2LBX79HklKsoR9H9d24A/SWnBWBBk65"};
const vault = { id: APP.vault, wrapped: APP.wrapped };
const master = () => C.generateMasterKey();

test("the recovery code opens what the app has sealed", async () => {
  const key = await locks.byCode(vault, ` ${APP.code.toLowerCase().replaceAll("-", " ").replace("0", "o").replace("1", "l")} `);
  const n = await locks.openNote({ id: APP.note, of: APP.note, vault: APP.vault, sealed: APP.sealed }, key);
  assert.equal(n.title, "Карта"); assert.match(n.body, /PIN: 1234/);
  assert.equal(await (await locks.openPicture(APP.sealedPicture, APP.picture.toLowerCase(), n.pictureKeys[APP.picture])).text(), "jpeg");
  assert.equal(await locks.byCode(vault, "nonsense"), null);
  assert.equal(await locks.byCode(vault, APP.code.replace("0123", "0124")), null);
  await assert.rejects(locks.openNote({ id: APP.note, of: APP.picture, vault: APP.vault, sealed: APP.sealed }, key), "it belongs to its own note");
});

test("after the code either key opens the other", async () => {
  const key = await locks.byCode(vault, APP.code), m = await master(), v = { ...vault, link: await locks.link(APP.vault, key, m) };
  const again = await locks.byPasskey(v, m);
  assert.equal((await locks.openNote({ id: APP.note, of: APP.note, vault: APP.vault, sealed: APP.sealed }, again)).title, "Карта");
  assert.equal(await C.decryptContent(await C.encryptContent("слова", m), await locks.masterOf(v, key)), "слова");
  assert.equal(await locks.byPasskey(v, await master()), null);
});

test("secrets are covered, as in the app", () => {
  assert.deepEqual(locks.field("Номер карты: 4111 1111 1111 1111"), { label: "Номер карты", isSecret: true, covered: "•••• 1111", shown: "4111 1111 1111 1111", copied: "4111111111111111" });
  assert.equal(locks.field("PIN: 12").covered, "••••••"); assert.equal(locks.field("Логин: a").isSecret, false);
  assert.equal(locks.field("Логин:"), null); assert.equal(locks.field("просто слова"), null);
});
