<p align="center"><img src="Common/Docs/Images/hero.jpg" alt="Murmeow on a Mac, an iPhone and in the browser"></p>

<h1 align="center">Murmeow</h1>
<p align="center"><b>A well for your memory.</b> Say it or write it down, and get it back when you need it.<br>
Speech, summaries and pictures are made on your own device.</p>

<p align="center">
<img alt="iOS 26" src="https://img.shields.io/badge/iOS%20·%20iPadOS-26-111?logo=apple">
<img alt="macOS 26" src="https://img.shields.io/badge/macOS-26-111?logo=apple">
<img alt="Swift" src="https://img.shields.io/badge/SwiftUI-111?logo=swift">
<img alt="Node 20" src="https://img.shields.io/badge/Web-Node%2020-111?logo=nodedotjs">
<br><a href="README.ru.md">На русском</a> · <a href="#start">Start</a> · <a href="#where-things-are">Where things are</a> · <a href="Common/Docs/RELEASE.md">Releases</a>
</p>

## Talk. The rest is done for you

| | | |
|:---:|:---:|:---:|
| <img src="Common/Docs/Images/iphone-feed.jpg" width="250" alt="The feed"> | <img src="Common/Docs/Images/iphone-recording.jpg" width="250" alt="A recording"> | <img src="Common/Docs/Images/iphone-notebooks.jpg" width="250" alt="Notebooks"> |
| **One feed**<br>recordings and notes by date | **A recording, read for you**<br>key points, tasks, promises | **Notebooks**<br>with covers drawn by the app |

- **Transcripts** in English, Russian and more, with the voices told apart.
- **What matters in them**: a short summary, tasks, who promised what to whom, and reminders you agree to first.
- **Questions to all recordings**, answered only from what was really said, with the source beside the answer.
- **A picture for every recording**, drawn in little squares by a model on the device.
- **Markdown notes** with tasks, tables, pictures and `[[links]]`. Private ones are locked with Face ID or Touch ID.

## Wherever you are

**Mac.** The same library in a window of its own, with keys for everything: hold Control to see them.

<img src="Common/Docs/Images/mac-recording.jpg" alt="A recording on the Mac">

**Browser.** Notes to read and write, notebooks, and the words of your recordings if you switch that on.

| | |
|:---:|:---:|
| <img src="Common/Docs/Images/web-feed.jpg" alt="The feed in the browser"> | <img src="Common/Docs/Images/web-recording.jpg" alt="A recording in the browser"> |

| | iPhone · iPad | Mac | Web |
|---|:---:|:---:|:---:|
| Record and transcribe | ● | ● | |
| Listen | ● | ● | |
| Read transcripts and summaries | ● | ● | ● if switched on |
| Write notes | ● | ● | ● |
| Notebooks | ● | ● | ● for notes |
| Locked notes | ● | ● | ● with a Passkey |
| Widgets, Live Activity, Siri | ● | | |

The library in these pictures is made up: [`Common/Docs/Demo`](Common/Docs/Demo).

## What leaves the device

By default, nothing you say or write: models are downloaded once, and after that they work without the internet. Syncing is your choice, and so is the place: a folder in any cloud, Google Drive, a Neon database or [your own server](Server/README.md).

> [!IMPORTANT]
> In a Neon database, open notes and the texts of recordings are **not encrypted**. The texts are sent only after you turn on *Settings → Storage → Neon database → Recording Texts*. Locked notes are always encrypted before they leave.

## Start

You need a Mac with Apple silicon, Xcode 26, [Rust](https://rustup.rs) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
rustup target add aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim
./Common/llama.sh       # once: llama.cpp, a checked download
./Common/tinyasr.sh     # once: TinyASR, built from source
xcodegen generate       # after every added or removed file
open Murmur.xcodeproj   # schemes “Murmur Mac” and “Murmur iOS”
```

The web: `cd Web && npm install && npm start`, with an `.env` made after `.env.example`.

<details><summary><b>Look around with the made-up library</b></summary>

In a simulator, add `-MurmurDemo <path to Common/Docs/Demo>` to the launch arguments of the scheme. It only fills an empty library, and never the real one on a Mac or an iPhone.

For the web, on a **throwaway** database, which is emptied:

```bash
cd Web
DEMO_DATABASE_URL=postgres://localhost:5599/demo node tests/demo.js
DATABASE_URL=postgres://localhost:5599/demo MURMEOW_KEY=$(openssl rand -hex 24) npm start
```
</details>

## Where things are

```mermaid
flowchart LR
  phone[iPhone · iPad] --- place
  mac[Mac] --- place
  place[(Your place:<br>folder, Drive,<br>Neon or server)] --- web[Browser]
```

| Folder | What is in it |
|---|---|
| [`Common`](Common) | What iPhone and Mac share: models, storage, sync, speech, analysis and most of the interface |
| [`iOS`](iOS) · [`Mac`](Mac) | Only what belongs to one of them |
| [`Web`](Web/README.md) | The browser version over the shared database |
| [`Server`](Server/README.md) | A server of your own, which keeps the sound too |
| [`Training`](Training/README.md) | How the small models were trained and measured |

In depth, in Russian: [features](Common/Docs/FEATURES.md), [the protocol](Common/Docs/PROTOCOL.md), [the database](Common/Docs/DATABASE.md), [releases](Common/Docs/RELEASE.md).

Outside the project is called **Murmeow**; inside, the targets and the data folder are still `Murmur`, because renaming them would lose recordings.

## Tests

```bash
xcodebuild test -project Murmur.xcodeproj -scheme 'Murmur Mac' -destination 'platform=macOS'
cd Web    && TEST_DATABASE_URL=postgres://localhost:5599/test npm test
cd Server && TEST_DATABASE_URL=postgres://localhost:5599/test npm test
```

The tests of `Web` and `Server` **empty the database** they run on. GitHub runs all of them on every change: [`ci.yml`](.github/workflows/ci.yml).

## Built on

[TinyASR](https://huggingface.co/TelegramMessenger/TinyASR), [WhisperKit](https://github.com/argmaxinc/WhisperKit), [GigaAM](https://huggingface.co/ai-sage/GigaAM-v4), [llama.cpp](https://github.com/ggml-org/llama.cpp), [Qwen](https://huggingface.co/Qwen), DreamShaper and others. The full list with licences is in the app: *Settings → Licenses*.
