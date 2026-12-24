# Tabou

**English** | [简体中文](README-ZH.md) | [Русский](README-RU.md)

Tabou is an Android app for chatting with AI, with more platforms coming soon. It stands out in two ways: a carefully made interface and support for end-to-end encrypted (E2EE) and TEE providers.

There is no telemetry. Your chats and API keys are stored on the device in an encrypted database.

<p>
  <img src="docs/images/en/pile.jpg" width="32%" alt="The AI finds four photos of Niagara Falls and sends them as a pile">
  <img src="docs/images/en/gallery.jpg" width="32%" alt="The same pile opened as a gallery">
  <img src="docs/images/en/chat.png" width="32%" alt="An end-to-end encrypted chat about a rental contract">
</p>

[Download the latest APK](https://github.com/Grisharik/tabou/releases/latest) (64-bit ARM). The interface is in English, Chinese and Russian.

## Providers

| Provider | Sign-in | Protection |
|---|---|---|
| OpenAI | API key | HTTPS |
| Anthropic (Claude) | API key | HTTPS |
| Grok | SuperGrok or X Premium subscription | HTTPS |
| OpenRouter | API key | HTTPS |
| Ollama, LM Studio | None | Runs on your own computer |
| Venice | API key | E2EE + TEE. Replies are encrypted but not authenticated |
| NEAR AI Cloud | API key | E2EE + TEE |
| Tinfoil | API key | E2EE + TEE |
| Enclave42 | API key | E2EE + TEE |
| Prem | API key | E2EE + TEE. The encryption key is not attested |
| Any dstack server | API key | TEE |
| Any OpenAI- or Claude-compatible API | API key, if needed | HTTPS |

With plain HTTPS the provider can read your messages. In the E2EE and TEE modes Tabou checks the server's hardware attestation first, and sends nothing if the check fails.

## Tools for the AI

Tabou comes with an isolated Ubuntu container that runs right on the phone, without root. The AI can run commands, work with files and send you the results, but it cannot reach your chats or keys. It can also browse the web and set up MCP servers for itself. You decide which actions are allowed, need your approval or are blocked.

## Build from source

You need Flutter 3.50.4, the Android SDK with NDK 28.2.13676358, and `make`.

```sh
git clone https://github.com/Grisharik/tabou.git
cd tabou
flutter pub get
flutter build apk --release --target-platform android-arm64
```

To get an APK that installs, add your own signing key first: create `android/key.properties` with `storeFile`, `storePassword`, `keyAlias` and `keyPassword`. Without it the APK is unsigned and does not include the Ubuntu container.

## License

Tabou is free software under the [GNU General Public License v3.0](LICENSE).

It includes open-source software, a font and photos made by other people. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Tabou is an independent project, not affiliated with the providers it supports.
