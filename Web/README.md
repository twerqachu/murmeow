# Murmeow for the web

Takes the place of Pumice in the browser: the notes with the look of the iPhone app, and less of everything else. It works on the database that Pumice and the apps already share, and never creates or alters a table there.

**There is:** the feed, reading and writing notes in Markdown (tasks, tables, pictures, `[[links]]`), search, tags; notebooks, to make and to put notes into; reminders for reading; the words and summaries of recordings, once “Recording Texts” is switched on in the app; the "Locked" section: encrypted Pumice notes, and those locked in the app for reading, opened by a Passkey in the browser; notes that were shared by a link before.

**There is not:** the sound of recordings (it is not in this database), changing recordings, making pins and reminders, renaming and deleting notebooks, changing notes locked in the app, drawings, new shared links, versions, and Pumice's agents, workers and bots.

## Run

```
npm install
cp .env.example .env    # DATABASE_URL, and MURMEOW_KEY if there is no Passkey for the address
npm start               # http://localhost:3000
```

On Vercel the root directory is `Web`, with the same two variables.

## Signing in

A Passkey belongs to one address. Those made for the old one work only there; at a new address sign in with `MURMEOW_KEY` once and add a Passkey under "About you". The key of the *encrypted* notes sits in the old Passkeys, so a Passkey of another address opens these notes only after the recovery code of the app has been typed there once (and once before at the old address). Without `MURMEOW_KEY` that way in is shut.

The key is in memory only: a reload, five minutes in another tab or the lock button ask for the Passkey again. How it is tied to the lock of the apps is in [PROTOCOL.md](../Common/Docs/PROTOCOL.md).

## With the apps

- Text goes into `public.documents`, where the apps pick it up. A save says which text it began from; if that has changed, the new text is kept as a note of its own.
- A rename also changes the app's own copy of the note (`murmeow.papers`, `murmeow.documents`), as the app does it: a rename and an edit together would otherwise look like one note deleted and another made, without its pin and notebooks.
- A document in a directory is in the notebook of that name (`Work/Plans/a.md` in “Work / Plans”), until it is taken out. The rule is in [PROTOCOL.md](../Common/Docs/PROTOCOL.md).
- What Pumice searches by (`embedding`) is emptied and made again there.

## The editor

`public/js/writing.js` holds the rules of the keys, the same as in the apps (`NoteEditing.swift`): change both. `public/js/editor.js` draws the text with [CodeMirror](https://codemirror.net), which lies ready in `public/js/vendor`, so the page needs no build. After changing its version: `npm install && npm run editor`.

## Test

Only on a throwaway database on this computer; the tests empty it.

```
TEST_DATABASE_URL=postgres://localhost:5599/test npm test
```
