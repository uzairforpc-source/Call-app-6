# Simple Call (Trrn Relay) — Android Gateway & iOS CallKit Companion

Simple Call bridges a rooted dual-SIM Android phone (holding the SIM cards) with a native iPhone app over the Android phone's Hotspot bridge. Calls, SMS/OTP messages, contacts, call logs, device controls, and live screen mirroring stay local and encrypted.

- **Android Gateway (`app/`)** — Kotlin + Jetpack Compose app (`applicationId`: `com.trrn.relay`, version `3.2.1` / build `43`) running encrypted WebSocket signaling (`SIG_ENC v1`) on port `47800`, directional AES-256-GCM UDP audio (native C `libopus` / Concentus fallback / IMA ADPCM / PCM) on port `47804`, and TCP screen mirroring on port `47806`.
- **iOS Companion App (`ios/SimpleCallActor/`)** — Native Swift + SwiftUI + CallKit + AppIntents app (`com.trrn.relay.actor`, version `3.2.1` / build `43`) with in-place Control Center controls, Home Screen widgets, Keychain-backed pairing storage, and a compressed HD WebP WhatsApp-style emoji pack (`whatsapp_emoji_sheet.webp`).
- **Magisk Module (`magisk/`)** — Privileged permission and whitelist overlay for `com.trrn.relay` (grants `CAPTURE_AUDIO_OUTPUT`, `MODIFY_AUDIO_ROUTING`, and `MODIFY_PHONE_STATE`).

---

## Repository Layout

- `app/` — Android Gateway/Terminal app (Kotlin, Jetpack Compose, C ALSA mixer helper `app/src/main/cpp/trrn_mixer.c`, native `libopus` JNI wrapper `app/src/main/cpp/trrn_opus_jni.c`, restart receiver, and persisted watchdog job)
- `ios/SimpleCallActor/` — Native iPhone app, CallKit integration, H.264 mirror viewer, `WhatsAppEmojiText.swift` emoji renderer, and `MessagesWidget` / Control Center extension
- `magisk/` — Magisk module files matching `com.trrn.relay`
- `.github/workflows/` — GitHub Actions CI workflows for building Android APK and iOS IPA artifacts
- `docs/PROTOCOL.md` — Wire protocol specification (`:47800` `SIG_ENC v1` WebSocket + `:47804` encrypted UDP audio)

---

## Security & Keystore Secrets

- **Encrypted Signaling (`SIG_ENC v1`)**: Every WebSocket message after `HELLO` — including `AUTH`, calls, SMS/OTPs, contacts, call logs, Wi-Fi passwords, session tokens, and audio keys — is encrypted per session with ephemeral ECDH P-256 key agreement and directional AES-256-GCM (`g2t` / `t2g`) plus strict monotonic sequence replay checks.
- **Directional UDP Audio Keys**: Both Android and iOS derive separate AES-256-GCM keys per direction with a 64-packet sliding replay window. **Update and install Android and iOS together** so signaling and audio encryption match.
- **Android Release Signing**: Uses the permanent original `app/signing/trrn-debug.p12` keystore (`androiddebugkey` / `android`, SHA-256 `08:25:6F:CD:95:63:3D:71:63:45:82:64:DF:09:E2:A2:2D:80:47:9D:3B:4A:23:C3:4A:C8:80:85:FA:2D:E5:6D`) with a sync-safe base64 copy at `app/signing/trrn-debug.p12.b64`. No GitHub Actions Secrets are required; CI verifies the exact SHA-256 fingerprint on every build so remote in-place updates from the iPhone app keep working.

---

## Building Artifacts

Native Android (`.apk`) and iOS (`.ipa`) builds run via GitHub Actions workflows in `.github/workflows/` (or locally in Android Studio / Xcode).
