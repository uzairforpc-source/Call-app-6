# Simple Call — Full Application Knowledge & Engineering Guardrails

This document is the living technical reference for **Simple Call** (`com.trrn.relay` on Android, `com.trrn.relay.actor` on iOS, `v3.0.8` / Build `39`). Update it on every architectural, protocol, build, or bugfix push so regressions are never reintroduced.

---

## 1. High-Level Architecture

Simple Call pairs a rooted dual-SIM **Android phone** (Gateway / "Actual phone") with an **iPhone** (Actor / "Phone") over the Android phone's local Wi-Fi Hotspot bridge:

1. **Encrypted Control & State Plane (TCP WebSocket `:47800`)**
   - Protected by `SIG_ENC v1` (`SignalingCipher.kt` / `SignalingCipher.swift`): ephemeral ECDH P-256 key agreement on `HELLO` + directional HKDF-SHA256 AES-256-GCM (`g2t` / `t2g`) with monotonic `sigSeq` replay protection.
   - `SignalingEnvelope` in Kotlin (`app/src/main/java/com/trrn/relay/protocol/TrrnProtocol.kt`) and Swift (`ios/SimpleCallActor/SimpleCallActor/Models.swift`) MUST keep **identical field names and types (132 fields)**.
2. **Real-Time Voice Plane (UDP `:47804`)**
   - Directional AES-256-GCM encryption (`TR` magic `0x5452`) with a 64-packet sliding `ReplayWindow`.
   - Codec: **Opus 16 kHz mono / 20 ms at 24 kbps (complexity 5, in-band FEC enabled, 15% loss hint)** (`flags = 0x05`) via `concentus` on Android and `SwiftOpus` (`Copus` + `OpusCtlHelper.c`) on iOS, with IMA-ADPCM (`0x03`) and raw PCM (`0x01`) fallbacks.
   - **Reorder-before-decode invariant**: Both Android (`GatewayAudioBridge.kt`) and iOS (`UdpAudioBridge.swift`) MUST reorder AES-GCM verified raw packets by sequence number *before* calling `decodeRawFrame`, recover single dropped Opus packets with `decodeFecFrame` (before blind PLC), and keep `UnfairLock` unheld during Opus decoding on iOS.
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
3. **Permanent Android Signing Key (`trrn-debug.p12` + `.p12.b64` — CRITICAL)**:
   - The **only** way to update the Android app is remotely through the iPhone app (`pm install -r -d -g`). Manual uninstall/reinstall on the Android device is NOT possible.
   - **Exact Original Keystore** (fetched from `https://github.com/uzairforpc-source/CallAppfinalest-` commit `e0bf656`, Git blob `e9a8f5b98b3611269c30b18e55f5926931bbdcb8`):
     - Path: `app/signing/trrn-debug.p12` (2,706 bytes, un-ignored via `!app/signing/trrn-debug.p12` in `.gitignore`)
     - Sync-safe ASCII backup: `app/signing/trrn-debug.p12.b64` (3,657 bytes — survives AI Studio restarts/syncs that strip binary `*.p12` files)
     - File SHA-256: `602e8e787bd6ce132062f9c97a8ceccfc403b8789ad23428c84e02cce9f027aa`
     - Certificate Subject/Issuer: `CN = Simple Call Debug, O = SimpleCall, C = US` (valid `Dec 19 2026` – `Dec 11 2056`)
     - Certificate SHA-256 Fingerprint: `08:25:6F:CD:95:63:3D:71:63:45:82:64:DF:09:E2:A2:2D:80:47:9D:3B:4A:23:C3:4A:C8:80:85:FA:2D:E5:6D`
     - StoreType: `PKCS12`, Alias: `androiddebugkey`, Store/Key Password: `android`
   - **Zero GitHub Secrets Required**: Both `app/build.gradle.kts` and `.github/workflows/android-apk.yml` use `app/signing/trrn-debug.p12` directly and automatically decode `app/signing/trrn-debug.p12.b64` if the binary `.p12` is missing.
   - **CI Fingerprint Pin**: `.github/workflows/android-apk.yml` fails immediately if the keystore's SHA-256 fingerprint does not match `08:25:6F:CD:95:63:3D:71:63:45:82:64:DF:09:E2:A2:2D:80:47:9D:3B:4A:23:C3:4A:C8:80:85:FA:2D:E5:6D`. **NEVER** replace or regenerate this keystore.
4. **Always Bump Version on Every Update**:
   - Every push/update MUST increment the version across all targets so the latest build can always be verified and updated cleanly:
     - `app/build.gradle.kts` (`versionCode` + `versionName`)
     - `app/src/main/java/com/trrn/relay/gateway/ActualChecklistHelper.kt` (`readAppVersion` fallback)
     - `magisk/module.prop` (`version` + `versionCode`)
     - `ios/SimpleCallActor/project.yml` (`MARKETING_VERSION` + `CURRENT_PROJECT_VERSION`)
     - `ios/SimpleCallActor/SimpleCallActor/Info.plist` (`CFBundleShortVersionString` + `CFBundleVersion`)
     - `ios/SimpleCallActor/MessagesWidget/Info.plist` (`CFBundleShortVersionString` + `CFBundleVersion`)
     - `ios/SimpleCallActor/SimpleCallActor/SettingsScreenView.swift` (displayed version strings)
5. **Gradle Kotlin DSL `java` Package Shadowing (`app/build.gradle.kts`)**:
   - Inside `android { ... }` in `.gradle.kts`, Gradle's `java` extension accessor (`JavaPluginExtension`) shadows the `java` package, so `java.util.Base64` fails with `Unresolved reference: util`. Always put `import java.util.Base64` at the top of `app/build.gradle.kts` (before `plugins { }`) and reference `Base64` directly.
6. **SwiftUI `Form` Expression Splitting & `URL.setResourceValues` Mutability**:
   - Keep `IosSettingsView.body`'s `Form` sections extracted into separate `@ViewBuilder private var ...Section: some View` properties (`SettingsScreenView.swift`) so Swift 5.9 / Xcode 16.4 never hits `unable to type-check this expression in reasonable time`. Keep `Preview Ringtone` and `Import Audio...` as separate `.buttonStyle(.borderless)` buttons.
   - `URL.setResourceValues(_:)` is mutating — always bind the receiver with `var` (e.g., `if var destUrl = cacheUrl`), never `let`.
   - Because Swift reports missing methods on `@ObservedObject` views as misleading `Binding<Subject>` dynamic-member errors, always cross-check `client.*` calls against `ActorClient*.swift` declarations before pushing (e.g., Live Activity toggle is `client.setDataLiveActivity(enabled:)`, not `setDataLiveActivityEnabled(_:)`).
7. **No Web Preview**:
   - The root Vite/React files are a minimal host shell only; do not add web preview UI.

---

## 5. Known Notes & Signing Caveats

- **iOS entitlements (`SimpleCallActor.entitlements`)**: `com.apple.developer.networking.HotspotConfiguration` builds cleanly in Xcode and is required for paid/enterprise auto-join, though free Apple ID / SideStore signing may strip it.
- **Root shell serialization (`RootShell.kt`)**: Commands intentionally serialize on the single persistent `su` session so stdout/stderr markers never interleave across the shared pipe; EOF now triggers an immediate shell reset so stale pipes recover cleanly.

---

## 6. Version History

- **`v3.0.8` (Build `39`)** — Fixed final Xcode 16.4 Release build error (`iphoneos18.5`):
  - Fixed `SettingsScreenView.swift:454` (`cannot call value of non-function type 'Binding<Subject>'` / `has no dynamic member 'setDataLiveActivityEnabled'`) by calling the actual method `client.setDataLiveActivity(enabled: next)` declared in `ActorClient.swift:1115`.
  - Audited all `client.*` references, property visibilities, and multi-line argument labels across all 29 Swift files (zero remaining mismatches).
- **`v3.0.7` (Build `38`)** — Fixed Xcode 16.4 Release build errors (`iphoneos18.5`):
  - Fixed `AndroidEmojiPicker.swift:267` (`cannot use mutating member on immutable value: 'destUrl' is a 'let' constant`) by changing `if let destUrl = cacheUrl` to `if var destUrl = cacheUrl`.
  - Fixed `SettingsScreenView.swift:41` (`the compiler is unable to type-check this expression in reasonable time`) by factoring all 10 `Form` sections in `IosSettingsView` into `@ViewBuilder private var ...Section: some View` properties while preserving all modifiers, alerts, sheets, file importers, and separate `.borderless` `Preview Ringtone` / `Import Audio...` buttons.
- **`v3.0.6` (Build `37`)** — Fixed Android Gradle Kotlin DSL build failure:
  - Fixed `app/build.gradle.kts` `Unresolved reference: util` (`java.util.Base64` shadowed by Gradle's `java` extension inside `android { ... }`) by adding top-level `import java.util.Base64` before `plugins { }` and calling `Base64.getDecoder().decode(cleanB64)`.
- **`v3.0.5` (Build `36`)** — iOS background/lock-screen reliability & ringtone preview fix:
  - **Background & Lock Screen keep-alive ("pinned")**: Persisted & restored `keepAliveWhileLocked` (default `true`) and `dataLiveActivityEnabled` (default `false`) from `UserDefaults` in `ActorClient.swift` (previously hardcoded on init). Hardened `BackgroundKeepAlive.swift` with `isActivelyRunning`, `AVAudioSession.routeChangeNotification` (0.25s resume) & `mediaServicesWereResetNotification` (0.4s recreate) observers, and `volume = 0.01` over pure zero-amplitude 2s PCM so iOS won't reclaim a `0.0`-muted player. In `ActorClient.handleAppEnteredBackground()`, acquires a `beginBackgroundTask(withName: "trrn-bg-handoff")` (ended on expiry or after 2s), restarts keep-alive if idle & bound, sends a heartbeat probe, and syncs the Live Activity. Updated `AndroidDataLiveActivity` Lock Screen card text to show `Calls Ready` / `Reconnecting`, and added a dedicated **`Background & Lock Screen`** section in `SettingsScreenView.swift` (Keep Alive When Locked + Pin on Lock Screen + guidance not to swipe-kill from App Switcher).
  - **Preview Ringtone bug fixed & expanded built-in presets**: Separated `Preview Ringtone` and `Import Audio...` out of their shared SwiftUI `Form` `HStack` into independent `.buttonStyle(.borderless)` rows in `SettingsScreenView.swift` (previously tapping Preview triggered `showRingtoneImporter = true`). Expanded `RingtonePreset` to 9 cases by adding `reflection` ("Reflection Chime"), `opening` ("Opening Bright"), and `digital` ("Digital Bell") synthesized as 24s 16 kHz mono WAVs in `Library/Sounds`. Updated `startRingtone` and `previewRingtone` in `NotificationHelper.swift` to loop real `AVAudioPlayer` audio under `.playback` (`.duckOthers`) — `.systemDefault` still returns `nil` to CallKit so real calls use the native iPhone system ringtone while in-app preview plays `Reflection Chime` instead of `AudioServicesPlayAlertSound(1005)`. `previewRingtone` pauses `BackgroundKeepAlive` and `stopPreview`/`audioPlayerDidFinishPlaying` resume it; `setRingtonePreset` stops any active preview before switching.
- **`v3.0.4` (Build `35`)** — Full deep audit and fixes:
  - **Call audio dropout / missing words fixed (Android + iOS)**: Reorder raw encrypted-verified Opus packets strictly by sequence *before* decoding (`decryptRawFrame`/`decodeRawFrame`), enabled in-band FEC recovery (`decodeFec`/`decodeFecFrame`) on 1-packet gaps before falling back to PLC, raised Opus bitrate `16 -> 24 kbps`, loss hint `10 -> 15%`, Android complexity `3 -> 5`, widened adaptive jitter profiles for 2.4 GHz Wi-Fi (Android `minTrackBuf * 6`, `uplinkQueue(20)`, removed blocking `delay(10L)` cushion loop; iOS decoded outside `UnfairLock`, gap fill `1..4`), and softened iOS mic noise gate (`gateFloor` `0.80`/`0.85`).
  - **Hotspot locked to 2.4 GHz always**: Removed `5 GHz` and `Auto (5→2.4)` options from `SettingsScreenView.swift`; locked `SmartNetworkManager.kt`, `TrrnRootBridge.kt`, `TrrnRootBridgeClient.kt`, `DeviceControlHelper.kt`, `GatewayForegroundService.kt`, `ActorClient+DeviceControls.swift`, `Models.swift`, and `AndroidControlWidgets.swift` to `2.4 GHz` (`BAND_2GHZ = 1`, `-b 2`). `hotspotBand` field stays in `SignalingEnvelope` to preserve 132-field parity.
  - **Automatic internet sharing (removed "Mobile Data Fallback" toggle)**: Removed the toggle from `AndroidWifiPickerSheet` (`ControlView.swift`). `SmartNetworkManager.ensureInternetBridgeRules()` never toggles `mobile_data`: it shares `wlan0` when Wi-Fi is connected, shares non-IMS `rmnet*`/`ccmni*` strictly when Wi-Fi is disconnected AND Android mobile data is ON, and removes stale mobile NAT rules otherwise.
  - **Contacts / Keypad Message button fix**: `IosMessagesView.applyPendingNavigation()` now checks and consumes `openAddress` on initial tab mount (previously only `.onChange(of: openAddress)` ran, which never fired on mount).
  - **Security & reliability fixes**: Restricted unencrypted pre-handshake messages in `ActorClient.handleIncomingText` to `HELLO`/`AUTH_ERROR`/`ERROR`; removed `NotificationCenter` observer leak in `ActorClient.shutdown()`; added `cancelledUssdRequestIds` check to `sendUssdReply` timeout; capped consecutive `AudioTrack.write` errors in `GatewayAudioBridge.kt`; aligned `DeviceControlHelper` silent ringer verification (`zenAfter == 2 || zenAfter == 3`); bounded `tcpAuthFailures` and guarded `normToPx` against `NaN`/`Infinity` in `ScreenMirrorManager.kt`; bumped fallback/diagnostic version strings in `ActualChecklistHelper.kt` and `GatewayAudioBridge.kt`.
- **`v3.0.3` (Build `34`)** — Restored the exact original `app/signing/trrn-debug.p12` (from `CallAppfinalest-` commit `e0bf656`, SHA-256 fingerprint `08:25:6F:CD:95:63:3D:71:63:45:82:64:DF:09:E2:A2:2D:80:47:9D:3B:4A:23:C3:4A:C8:80:85:FA:2D:E5:6D`), added sync-safe `app/signing/trrn-debug.p12.b64` auto-restore in both Gradle and CI, pinned the SHA-256 fingerprint in `.github/workflows/android-apk.yml` so no APK can ever be built with the wrong key, and bumped all targets.
- **`v3.0.2` (Build `33`)** — Fixed all confirmed audit bugs across `TrrnInCallService.kt`, `CallRecorder.kt`, `ContactsSmsHelper.kt`, `SmartNetworkManager.kt`, `DeviceControlHelper.kt`, `RootShell.kt`, `SmsReceiver.kt`, `ApkUpdateManager.kt`, `GatewayForegroundService.kt`, `CallKitManager.swift`, `BackgroundKeepAlive.swift`, and `OtpExtractor.swift`.
- **`v3.0.1` (Build `32`)** — Temporary revert to Secrets-only signing while locating the original keystore.
- **`v3.0.0` (Build `31`)** — `SIG_ENC v1` encrypted signaling, directional AES-256-GCM Opus audio, modularized iOS views/extensions & Android gateway helpers, exact WhatsApp-for-Android HD WebP emoji sheet, iOS 18 Control Center controls (`APP_EXTENSION` + `@available(iOS 17.0, *)` fixes).
