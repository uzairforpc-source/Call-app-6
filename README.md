# Simple Call (Trrn Relay) — Android Gateway & iOS CallKit Companion

Simple Call bridges a rooted dual-SIM Android phone (holding the SIM cards) with a native iPhone app over the Android phone's Hotspot bridge. Calls, SMS/OTP messages, contacts, call logs, device controls, and live screen mirroring stay local and encrypted.

- **Android Gateway (`app/`)** — Kotlin + Jetpack Compose app (`applicationId`: `com.trrn.relay`, version `3.0.0` / build `31`) running encrypted WebSocket signaling (`SIG_ENC v1`) on port `47800`, directional AES-256-GCM UDP audio (Opus / IMA ADPCM / PCM) on port `47804`, and TCP screen mirroring on port `47806`.
- **iOS Companion App (`ios/SimpleCallActor/`)** — Native Swift + SwiftUI + CallKit + AppIntents app (`com.trrn.relay.actor`, version `3.0.0` / build `31`) with in-place Control Center controls, Home Screen widgets, Keychain-backed pairing storage, and a compressed HD WebP WhatsApp-style emoji pack (`whatsapp_emoji_sheet.webp`).
- **Magisk Module (`magisk/`)** — Privileged permission and whitelist overlay for `com.trrn.relay` (grants `CAPTURE_AUDIO_OUTPUT`, `MODIFY_AUDIO_ROUTING`, and `MODIFY_PHONE_STATE`).

---

## Repository Layout

- `app/` — Android Gateway/Terminal app (Kotlin, Jetpack Compose, C ALSA mixer helper `app/src/main/cpp/trrn_mixer.c`, restart receiver, and persisted watchdog job)
- `ios/SimpleCallActor/` — Native iPhone app, CallKit integration, H.264 mirror viewer, `WhatsAppEmojiText.swift` emoji renderer, and `MessagesWidget` / Control Center extension
- `magisk/` — Magisk module files matching `com.trrn.relay`
- `.github/workflows/` — GitHub Actions CI workflows for building Android APK and iOS IPA artifacts
- `docs/PROTOCOL.md` — Wire protocol specification (`:47800` `SIG_ENC v1` WebSocket + `:47804` encrypted UDP audio)

---

## Security & Keystore Secrets

- **Encrypted Signaling (`SIG_ENC v1`)**: Every WebSocket message after `HELLO` — including `AUTH`, calls, SMS/OTPs, contacts, call logs, Wi-Fi passwords, session tokens, and audio keys — is encrypted per session with ephemeral ECDH P-256 key agreement and directional AES-256-GCM (`g2t` / `t2g`) plus strict monotonic sequence replay checks.
- **Directional UDP Audio Keys**: Both Android and iOS derive separate AES-256-GCM keys per direction with a 64-packet sliding replay window. **Update and install Android and iOS together** so signaling and audio encryption match.
- **Android Release Signing via GitHub Secrets**: Add these four secrets in your GitHub repository (**Settings → Secrets and variables → Actions**):
  - `TRRN_KEYSTORE_BASE64` — Base64-encoded `.p12` keystore (`base64 -w0 app/signing/trrn-debug.p12`)
  - `TRRN_KEYSTORE_PASSWORD` — Keystore password
  - `TRRN_KEY_ALIAS` — Key alias inside the keystore
  - `TRRN_KEY_PASSWORD` — Private key password
  Once those secrets are saved and verified on a green build, delete `app/signing/trrn-debug.p12` from the repository.

---

## Building Artifacts

Native Android (`.apk`) and iOS (`.ipa`) builds run via GitHub Actions workflows in `.github/workflows/` (or locally in Android Studio / Xcode).
