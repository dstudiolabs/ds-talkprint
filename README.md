# DS TalkPrint

Hold ⌥, speak, release — the text is already at your cursor. Ukrainian and Russian, your own words and names, in any Mac app. Free, recognized on your Mac.

[![Latest release](https://img.shields.io/github/v/release/dstudiolabs/ds-talkprint?label=download&color=C6F43F&labelColor=0E0F12)](https://github.com/dstudiolabs/ds-talkprint/releases)
[![macOS 14.0+](https://img.shields.io/badge/macOS-14.0%2B-0E0F12)](https://dstudio.com.ua/soft/ds-talkprint/)
[![License: MIT](https://img.shields.io/badge/license-MIT-0E0F12)](LICENSE)

<p align="center">
  <img src="docs/en-15-hud-listening.png" width="600" alt="DS TalkPrint — hud listening">
  <img src="docs/en-12-panel.png" width="300" alt="DS TalkPrint — panel">
  <img src="docs/en-06-settings-recognition.png" width="300" alt="DS TalkPrint — settings recognition">
</p>

Hold the ⌥ key and talk. Let go, and your words are already in Telegram, email, a document or the terminal. No window switching, no “Start Dictation”, no cloud.

## Features

- **One key** — Hold ⌥ — it listens, let go — it inserts. ⌥ combined with another key doesn’t trigger dictation, so your usual shortcuts still work.
- **Two languages at once** — Listens for Ukrainian and Russian in parallel and picks the one it’s sure of. Or pin them: left ⌥ for one language, right ⌥ for the other.
- **Your words** — Company names, people, jargon — add them to your dictionary. Fix a word after it’s inserted, and the app learns the name by itself.
- **Smart cleanup (optional)** — Uses your own AI to drop the “um, basically”, handle “no, not at five, at six” and polish the style. Off until you turn it on.
- **Ignores passwords** — Never types into password fields. Restores your clipboard exactly as it was, so what you copied isn’t lost.
- **Beautiful** — A capsule with a living logo listens, and words arc one by one toward your cursor. A small thing, but it’s a joy every day.

17 interface languages (follows the system, switchable in Settings), light and dark theme, built-in update check.
Everything runs on your Mac — no accounts, no servers of ours.

## Install

**Download:** [DS-TalkPrint.dmg](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint.dmg) (or [DS-TalkPrint.zip](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint.zip)) from the [latest release](https://github.com/dstudiolabs/ds-talkprint/releases) or from
[dstudio.com.ua/soft/ds-talkprint](https://dstudio.com.ua/soft/ds-talkprint/). Open the .dmg and drag **DS TalkPrint** to Applications.
The app is signed with a Developer ID and notarized by Apple.

**Homebrew:**

```sh
brew tap dstudiolabs/tap
brew trust dstudiolabs/tap   # Homebrew 5 asks to trust third-party taps once
brew install --cask ds-talkprint
```

Requires macOS 14.0 or later, Apple Silicon or Intel.

## Build from source

Needs Xcode Command Line Tools (`xcode-select --install`) and Python 3 — no Xcode project, no SwiftPM.

```sh
git clone https://github.com/dstudiolabs/ds-talkprint.git
cd ds-talkprint
bin/build.sh dictation               # → build/dictation/DS TalkPrint.app
bin/build.sh dictation --universal   # arm64 + x86_64
```

Without a signing certificate the app is signed ad-hoc (`SIGN_ID=-`); set `SIGN_ID="Developer ID Application: …"` to use yours.

Layout: `dictation/` — the app (`app.conf`, `Sources/`, `i18n/`), `DStudioKit/` — the shared base of DStudio apps
(theme, onboarding, settings, permissions, components, updates), `tools/strings.py` — builds the localizations and stops
the build if a string is missing in any language.

## Credits

- [whisper.cpp](https://github.com/ggml-org/whisper.cpp) — MIT
- Whisper models — [openai/whisper](https://github.com/openai/whisper), MIT; downloaded on demand from [Hugging Face](https://huggingface.co/ggerganov/whisper.cpp) with a SHA-256 check

## License

[MIT](LICENSE) © 2026 DStudio. Made in [DStudio](https://dstudio.com.ua) — more free apps: <https://dstudio.com.ua/soft>.

## Українською

**DS TalkPrint** — Затисніть ⌥ — говоріть, відпустіть — текст уже біля курсора. Українська й російська, ваші слова й назви, у будь-якій програмі Mac. Безкоштовно, розпізнавання на самому Mac.

- Завантажити: [DS-TalkPrint.dmg](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint.dmg) (або [.zip](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint.zip)), macOS 14.0+, Apple Silicon і Intel.
- Через Homebrew: `brew tap dstudiolabs/tap && brew trust dstudiolabs/tap && brew install --cask ds-talkprint`
- Сторінка програми: <https://dstudio.com.ua/soft/ds-talkprint/>

Безкоштовно, відкритий код (MIT). Працює на вашому Mac, без наших серверів.
