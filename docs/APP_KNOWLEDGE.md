# Simple Call — Full Application Knowledge & Engineering Guardrails

This document is the living technical reference for **Simple Call** (`com.trrn.relay` on Android, `com.trrn.relay.actor` on iOS, `v3.0.0` / Build `31`). Update it on every architectural, protocol, build, or bugfix push so regressions are never reintroduced.

---

## 1. High-Level Architecture

Simple Call pairs a rooted dual-SIM **Android phone** (Gateway / "Actual phone") with an **iPhone** (Actor / "Phone") over the Android phone's local Wi-Fi Hotspot bridge:

1. **Encrypted Control & State Plane (TCP WebSocket `:47800`)**
   - Protected by `SIG_ENC v1` (`SignalingCipher.kt` / `SignalingCipher.swift`): ephemeral ECDH P-256 key agreement on `HELLO` + directional HKDF-SHA256 AES-256-GCM (`g2t` / `t2g`) with monotonic `sigSeq` replay protection.
   - `SignalingEnvelope` in Kotlin (`app/src/main/java/com/trrn/relay/protocol/TrrnProtocol.kt`) and Swift (`ios/SimpleCallActor/SimpleCallActor/Models.swift`) MUST keep **identical field names and types (132 fields)**.
2. **Real-Time Voice Plane (UDP `:47804`)**
   - Directional AES-256-GCM encryption (`TR` magic `0x5452`) with a 64-packet sliding `ReplayWindow`.
   - Codec: **Opus 16 kHz mono / 20 ms** (`flags = 0x05`) via `concentus` on Android and `SwiftOpus` (`Copus` + `OpusCtlHelper.c`) on iOS, with IMA-ADPCM (`0x03`) and raw PCM (`0x01`) fallbacks.
   - Audio routing & hardware muting on rooted Android live in `VirtualAudioRouter.kt` and native ALSA mixer helper `app/src/main/cpp/trrn_mixer.c` (`libtrrn_mixer.so`).
3. **Screen Mirror & Fast Touch Plane (TCP `:47806`)**
   - `TS` v2 H.264 Annex-B hardware stream decoded off-MainActor via `H264MirrorDecoder.swift` (`VideoToolbox` + `AVSampleBufferDisplayLayer`) with JPEG v1 fallback and `<3 ms` `TCP_NODELAY` `DOWN/MOVE/UP/SWIPE/KEY` commands.
4. **Discovery Beacons (UDP `:47805`)**
   - Periodic Hotspot subnet broadcasts + mDNS (`_trrn._tcp`) + `NEHotspotConfigurationManager` auto-join on iOS.

---

## 2. Android Codebase Map (`app/`)

- `MainActivity.kt` / `ui/`: Jetpack Compose dashboard, QR pairing, permissions, Magisk/root status.
- `gateway/GatewayForegroundService.kt`: Foreground WebSocket/UDP service orchestrating calls, SMS, contacts, call logs, device controls, USSD, OTA APK updates, and mirror sessions.
  - `gateway/GatewayEnvelopeBuilder.kt`: Stateless `HOST_STATUS` & `DEVICE_STATE` envelope builders + Hotspot interface priority ranking.
  - `gateway/GatewayNotificationHelper.kt`: Notification channels, persistent service notification, and 2.2s incoming-call ACK safety fallback ringtone.
  - `gateway/GatewayUssdHelper.kt`: `TelephonyManager.sendUssdRequest` + `InteractiveUssdBridge` fallback session manager.
- `gateway/VirtualAudioRouter.kt` (**DO NOT REFACTOR CASUALLY**): Rooted Tinymix/ALSA + `AudioRecord`/`AudioTrack` voice bridge and local speaker/earpiece/mic muting during relay calls.
- `gateway/GatewayRestartReceiver.kt` & `GatewayWatchdogJobService.kt`: Swipe-away alarm restart (offloaded onto a background daemon `Thread` in `onTaskRemoved`) + persisted 15-minute `JobScheduler` watchdog. Requires `SCHEDULE_EXACT_ALARM` in `AndroidManifest.xml`.
- `gateway/SmartNetworkManager.kt` & `DeviceControlHelper.kt`: Dual-SIM data toggle/slot switch, Hotspot credentials & band, Wi-Fi scan/connect/disconnect (keeping SoftAP DBS intact), Bluetooth, Flashlight, Airplane Mode, Ringer Mode, Battery, Screen Wake/Lock, and 4 volume streams.
- `data/AppPreferences.kt`: SharedPreferences storage for pairing, tokens, audio toggles, hotspot settings, and sync cursors.

---

## 3. iOS Codebase Map (`ios/SimpleCallActor/`)

- `SimpleCallActor/` (Main App Target — `com.trrn.relay.actor`):
  - `ActorClient.swift` + `ActorClient+Messages.swift` + `ActorClient+DeviceControls.swift` + `ActorClient+DiagnosticsAndMirror.swift`: Single `@MainActor final class ActorClient` managing connection lifecycle, `SIG_ENC v1`, CallKit, USSD, SMS/OTP, device controls, Wi-Fi picker, screen mirror, diagnostics, and OTA `.apk`/`.zip` uploader.
  - `PhoneViews.swift`, `PairingAndKeypadViews.swift`, `RecentsAndContactsViews.swift`, `MessagesViews.swift`, `SmsThreadViews.swift`: Native SwiftUI tabs and SMS thread UI.
  - `AndroidEmojiPicker.swift` & `WhatsAppEmojiText.swift`: Loads `whatsapp_emoji_catalog.json` (1,895 base / 3,470 total tiles) and slices `whatsapp_emoji_sheet.webp` (4092x3696, 64x64 tiles at 66 px pitch) cached once into `Caches/whatsapp_emoji_sheet_wa_hd_v2.png`.
  - `CallScreensView.swift`, `ControlView.swift`, `SettingsScreenView.swift`, `H264MirrorView.swift`: Active call overlay, H.264 screen mirror, Wi-Fi picker, settings, 12 color themes, audio chip & Wi-Fi tech diagnostic exporters.
  - `NotificationHelper.swift`, `CallKitManager.swift`, `BackgroundKeepAlive.swift`, `UdpAudioBridge.swift`, `SmsLocalStore.swift`, `OtpExtractor.swift`.
- `Shared/` (Compiled into **BOTH** `SimpleCallActor` AND `MessagesWidget` — `-DAPP_EXTENSION` set ONLY on `MessagesWidget`):
  - `SharedWidgetStore.swift`: App Group `group.com.trrn.relay.actor` snapshots, coalesced 3-minute pending command queue, Darwin notifications (`com.trrn.relay.actor.controlCommand` / `controlStateUpdated`), and `AndroidDataAttributes` Live Activity.
  - `AndroidControlIntents.swift`: Interactive `AppIntent` / `AudioPlaybackIntent` / `SetValueIntent` definitions for Home Screen widgets, Lock Screen widgets, Live Activity, and iOS 18 Control Center.
- `MessagesWidget/` (Extension Target — `com.trrn.relay.actor.MessagesWidget`):
  - `MessagesWidget.swift` & `AndroidControlWidgets.swift`: Home/Lock Screen widgets, Dynamic Island Live Activity, and iOS 18 Control Center controls (`AndroidMobileDataControlWidget`, `AndroidDataSimSwitchControlWidget`, `AndroidDataSim1ControlWidget`, `AndroidDataSim2ControlWidget`, `AndroidWifiControlWidget`, `AndroidWifiPickerControlWidget`).

---

## 4. Critical Build & Platform Invariants (Never Break These!)

1. **`APP_EXTENSION` Guard on `ControlCenter.shared`**:
   - `SharedWidgetStore.swift` is compiled into both `SimpleCallActor` and `MessagesWidget`.
   - `ControlCenter.shared` is **unavailable in app extensions**. Always keep `#if compiler(>=6.0) && !APP_EXTENSION` around `ControlCenter.shared.reloadControls(...)` and `ControlCenter.shared.reloadAllControls()`.
   - When an intent runs in `MessagesWidget`, WidgetKit reloads the triggering control automatically, while `SharedControlCommandBridge.postDarwinStateUpdatedSignal()` wakes the main app to sync in-app UI & reload Control Center from the app process.
2. **Minimum Deployment Target `iOS 16.0` vs iOS 17/18 APIs**:
   - `project.yml` sets `deploymentTarget: iOS: "16.0"` for both targets.
   - `AudioPlaybackIntent` and `WidgetConfigurationIntent` require **`@available(iOS 17.0, *)`** (never `@available(iOS 16.0, *)`).
   - All `ControlWidget`, `ControlValueProvider`, `SetValueIntent`, and `OpenAndroidWifiPickerIntent` declarations require **`#if compiler(>=6.0)` + `@available(iOS 18.0, *)`**.
   - Any call to `ToggleAndroidControlIntent` inside widgets must stay inside `if #available(iOS 17.0, *)` or `@available(iOS 17.0, *)`.
3. **Android Instant Signing (Private Repo)**:
   - `app/signing/trrn-debug.p12` and `app/signing/signing.properties` are bundled in this private repository (un-ignored via `!app/signing/trrn-debug.p12` in `.gitignore`) so GitHub Actions and local Gradle builds sign Release & Debug APKs immediately without configuring GitHub Secrets.
   - If `TRRN_KEYSTORE_BASE64`, `TRRN_KEYSTORE_PASSWORD`, `TRRN_KEY_ALIAS`, and `TRRN_KEY_PASSWORD` are all set in GitHub Actions Secrets, CI automatically uses them instead.
   - Keep using the same committed `trrn-debug.p12` across pushes so future APK updates install cleanly in-place without uninstalling.
4. **No Web Preview**:
   - The root Vite/React files are a minimal host shell only; do not add web preview UI.
