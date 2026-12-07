# DS TalkPrint

Hold ⌥, speak, release — the text is already at your cursor. 41 speech languages, two at once, your own words and names, in any app. Free, recognized on your computer.

[![Latest release](https://img.shields.io/github/v/release/dstudiolabs/ds-talkprint?label=download&color=C6F43F&labelColor=0E0F12)](https://github.com/dstudiolabs/ds-talkprint/releases)
[![macOS 14.0+](https://img.shields.io/badge/macOS-14.0%2B-0E0F12)](#macos)
[![Windows 10/11](https://img.shields.io/badge/Windows-10%20%7C%2011-0E0F12)](#windows)
[![License: MIT](https://img.shields.io/badge/license-MIT-0E0F12)](LICENSE)

**Download for macOS:** [DS-TalkPrint.dmg](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint.dmg) · **for Windows:** [DS-TalkPrint-Setup.exe](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint-Setup.exe) · [all files](https://github.com/dstudiolabs/ds-talkprint/releases)

<p align="center"><img src="docs/demo.gif" width="96%" alt="DS TalkPrint in action — animation from dstudio.com.ua/soft"></p>

<p align="center">
  <img src="docs/en-15-hud-listening.png" width="96.0%" alt="DS TalkPrint — dictation pill: listening" title="DS TalkPrint — dictation pill: listening">
</p>
<p align="center">
  <img src="docs/en-12-panel.png" width="35.3%" alt="DS TalkPrint — menu bar panel" title="DS TalkPrint — menu bar panel">
  <img src="docs/en-18-general-two-langs.png" width="49.1%" alt="DS TalkPrint — settings: general, two languages" title="DS TalkPrint — settings: general, two languages">
</p>
<p align="center">
  <img src="docs/en-06-settings-recognition.png" width="32.0%" alt="DS TalkPrint — settings: recognition" title="DS TalkPrint — settings: recognition">
  <img src="docs/en-07-settings-words.png" width="32.0%" alt="DS TalkPrint — settings: dictionary" title="DS TalkPrint — settings: dictionary">
  <img src="docs/en-08-settings-smart.png" width="32.0%" alt="DS TalkPrint — settings: smart polish" title="DS TalkPrint — settings: smart polish">
</p>

Hold the ⌥ key and talk. Let go, and your words are already in Telegram, email, a document or the terminal. No window switching, no “Start Dictation”, no cloud.

> **Recognition, on your computer:** on macOS 26 and later — Apple’s built-in on-device speech recognition (fast) or the Whisper model; on macOS 14–15 and on Windows — the Whisper model (installed in Components with one button). 41 speech languages, one or two at a time.

## Features

- **One key** — Hold ⌥ — it listens, let go — it inserts. ⌥ combined with another key doesn’t trigger dictation, so your usual shortcuts still work.
- **Two languages at once** — Pick a main language and, if you want, a second one — out of 41. The app tells them apart by itself; on Mac you can also pin them: left ⌥ for one language, right ⌥ for the other.
- **Your words** — Company names, people, jargon — add them to your dictionary. Fix a word after it’s inserted, and the app learns the name by itself.
- **Smart cleanup (optional)** — Uses your own AI to drop the “um, basically”, handle “no, not at five, at six” and polish the style. Off until you turn it on.
- **Ignores passwords** — Never types into password fields. Restores your clipboard exactly as it was, so what you copied isn’t lost.
- **Beautiful** — A capsule with a living logo listens, and words arc one by one toward your cursor. A small thing, but it’s a joy every day.

17 interface languages (follows the system, switchable in Settings), light and dark theme, built-in update check.
Everything runs on your computer — no accounts, no servers of ours.

## Install

### macOS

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

### Windows

**Download:** [DS-TalkPrint-Setup.exe](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint-Setup.exe) — installs for the current user, no admin rights needed.
Also: [DS-TalkPrint-Portable.zip](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint-Portable.zip) (portable, settings next to the program) and
[DS-TalkPrint.msi](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint.msi) (per-user, for company deployment via GPO/Intune).

Requires Windows 10 or 11, 64-bit. The Windows build is not code-signed yet, so SmartScreen may say
“Windows protected your PC” — click **More info → Run anyway**. Checksums: `SHA256SUMS-windows.txt` in the
[latest release](https://github.com/dstudiolabs/ds-talkprint/releases). The app checks for updates itself.

## Build from source

This repository holds the macOS app. Needs Xcode Command Line Tools (`xcode-select --install`) and Python 3 —
no Xcode project, no SwiftPM.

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

**DS TalkPrint** — Затисніть ⌥ — говоріть, відпустіть — текст уже біля курсора. 41 мова мовлення, дві одночасно, ваші слова й назви, у будь-якій програмі. Безкоштовно, розпізнавання на вашому комп’ютері.

- macOS 14.0+ (Apple Silicon і Intel): [DS-TalkPrint.dmg](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint.dmg) (або [.zip](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint.zip)).
- Через Homebrew: `brew tap dstudiolabs/tap && brew trust dstudiolabs/tap && brew install --cask ds-talkprint`
- Windows 10/11 (64-біт): [DS-TalkPrint-Setup.exe](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint-Setup.exe) — без прав адміністратора; також [портативний .zip](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint-Portable.zip) і [.msi](https://github.com/dstudiolabs/ds-talkprint/releases/latest/download/DS-TalkPrint.msi) для компаній. Підпису Windows поки немає — SmartScreen може попередити: «Докладніше» → «Виконати в будь-якому разі».
- Сторінка програми: <https://dstudio.com.ua/soft/ds-talkprint/>

Безкоштовно, відкритий код (MIT). Працює на вашому комп’ютері, без наших серверів.
