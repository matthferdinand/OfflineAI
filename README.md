# Offline AI Chat

A fully offline roleplay chat app for iPhone (iOS 17+), built with SwiftUI and
[llama.cpp](https://github.com/ggml-org/llama.cpp).

The app contains no networking code, no analytics and no content filter. How a model behaves
depends on the model you choose.

## Build on Codemagic (no Mac needed)

1. Push this folder to a Git repository (GitHub, GitLab or Bitbucket).
2. In Codemagic, add the repository and choose **codemagic.yaml** as the configuration.
3. Start the workflow **iOS unsigned IPA**.
4. Download `OfflineAIChat.ipa` from the build's artifacts.
   If the build fails, `xcodebuild.log` is in the artifacts too.

The llama.cpp XCFramework (release `b13171`, pinned by checksum in
`Packages/LlamaKit/Package.swift`) is downloaded by the build machine while building.

## Install

The IPA is **unsigned**, so iOS will not install it as it is. Sign and install it with a
sideloading tool such as Sideloadly or AltStore, using your Apple ID. With a free Apple ID the
app has to be re-installed every 7 days.

## Add a model

Models are not included. Get a quantized chat model in `.gguf` format, then in the app open
**Settings → Model → Import .gguf file**.

| iPhone RAM | Suggested size |
|---|---|
| 4 GB | 1B model, Q4_K_M (under 1 GB) |
| 6 GB | 2–3B model, Q4_K_M (about 2 GB) |
| 8 GB or more | 3B model, Q4_K_M (about 2 GB); 8B (about 4.9 GB) may run out of memory |

For German, pick a model that is known to handle German well (for example recent Qwen,
Llama or Gemma instruct or roleplay variants). Very small models write noticeably weaker German.

Chat templates are read from the model file. Templates that llama.cpp does not recognise fall
back to ChatML.

## Project layout

```
project.yml              XcodeGen project definition (run: xcodegen generate)
codemagic.yaml           Cloud build producing the unsigned IPA
Packages/LlamaKit        Swift package wrapping the llama.cpp XCFramework
App/Engine               llama.cpp calls, prompt building, context trimming
App/Models               Characters, personas, messages, settings
App/Services             Storage, model files, app lock, generation control
App/Views                SwiftUI screens
```

## Core memories

Long-press a message and choose **Pin to Memory**, or edit a character and use the **Memories**
section. Memories are part of the system prompt, so they are never trimmed.

## Long chats

The model's KV cache is kept between replies, so only new text is processed. It is stored in
8-bit (`q8_0`) where the model allows it. When a chat no longer fits, about a quarter of the
context is freed at once and, with **Auto-Summarize Older Messages** on, summarized first.
Reopening the app, switching character or persona, pinning a memory or editing the card
processes the whole prompt once more.

## Privacy notes


- Chats are stored as JSON inside the app's sandbox with iOS file protection.
- Chats and characters are part of a normal iPhone/iCloud device backup if you have backups
  turned on. Model files are excluded from backups.
