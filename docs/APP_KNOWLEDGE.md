# Simple Call — Full Application Knowledge & Engineering Guardrails

This document is the living technical reference for **Simple Call** (`com.trrn.relay` on Android, `com.trrn.relay.actor` on iOS, `v3.2.1` / Build `43`). Update it on every architectural, protocol, build, or bugfix push so regressions are never reintroduced.

---

## 1. High-Level Architecture

Simple Call pairs a rooted dual-SIM **Android phone** (Gateway / "Actual phone") with an **iPhone** (Actor / "Phone") over the Android phone's local Wi-Fi Hotspot bridge:

1. **Encrypted Control & State Plane (TCP WebSocket `:47800`)**
   - Protected by `SIG_ENC v1` (`SignalingCipher.kt` / `SignalingCipher.swift`): ephemeral ECDH P-256 key agreement on `HELLO` + directional HKDF-SHA256 AES-256-GCM (`g2t` / `t2g`) with monotonic `sigSeq` replay protection.
   - `SignalingEnvelope` in Kotlin (`app/src/main/java/com/trrn/relay/protocol/TrrnProtocol.kt`) and Swift (`ios/SimpleCallActor/SimpleCallActor/Models.swift`) MUST keep **identical field names and types (132 fields)**.
2. **Real-Time Voice Plane (UDP `:47804`)**
   - Directional AES-256-GCM encryption (`TR` magic `0x5452`) with a 64-packet sliding `ReplayWindow`.
   - Codec: **Adaptive Opus 16 kHz mono / 20 ms (20–36 kbps, complexity 4–5, in-band FEC enabled, 5–35% loss hint)** (`flags = 0x05`, starting at `28 kbps` / `20%` loss hint) via native C `libopus 1.5.2` JNI (`libtrrn_opus.so`, `trrn_opus_jni.c` + `NativeOpus.kt`) with pure-Java `concentus` fallback on Android, and `SwiftOpus` (`Copus` + `OpusCtlHelper.c`) on iOS, plus IMA-ADPCM (`0x03`) and raw PCM (`0x01`) fallbacks.
   - **Reorder-before-decode, low-latency & clock-drift invariant**: Both Android (`GatewayAudioBridge.kt`) and iOS (`UdpAudioBridge.swift`) reorder AES-GCM verified raw packets by sequence number *before* calling `decodeRawFrame`, recover single dropped Opus packets with `decodeFecFrame` (before blind PLC), feed live RX loss/jitter into `AdaptiveOpusController`, maintain tight low-latency cushions (`40–60 ms` prebuffer / `120–200 ms` queue cap / `40–80 ms` reorder cap on Android; `40–80 ms` prebuffer / `100–200 ms` max / `40–80 ms` reorder cap on iOS; `10 ms` CoreAudio `preferredIOBufferDuration`), apply responsive ±0.4% linear clock-drift micro-resampling so delay never creeps upward, and keep `UnfairLock` unheld during Opus decoding and RX DSP on iOS.
   - **Call-Only Hotspot Isolation (`TRRN_CALL_ISO`)**: During `DIALING`/`RINGING`/`ACTIVE`, `SmartNetworkManager.setCallIsolationActive(true)` inserts a dedicated `TRRN_CALL_ISO` chain at position 1 of `iptables`/`ip6tables` `FORWARD` dropping forwarded traffic to/from Hotspot interfaces (`ap+`, `swlan+`, `softap+`, `wlan1`, vendor SAP/tether) so Wi-Fi and mobile data do NOT traverse the Hotspot during calls while keeping local `INPUT`/`OUTPUT` (`:47800` WebSocket, `:47804` UDP voice) and Android VoLTE/IMS untouched. Never run `svc data disable` or `svc wifi disable` during calls. On hangup/stop, `TRRN_CALL_ISO` is removed and `ensureInternetBridgeRules()` restores sharing immediately.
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

- **`v3.2.1` (Build `43`)** — Completed remaining audit hardening items & boot-time root Hotspot safeguard (zero changes to `v3.2.0` Call-Only Isolation or low-latency buffer targets):
  - **CI `libopus 1.5.2` SHA-256 verification** (`.github/workflows/android-apk.yml`): Pinned official Xiph SHA-256 digest (`65c1d2f78b9f2fb20082c38cbe47c951ad5839345876e46941612ee87f9a7ce1`) with `sha256sum -c -` before extraction, deleting corrupt downloads on mismatch.
  - **Native Opus ctl error propagation** (`trrn_opus_jni.c`, `NativeOpus.kt`, `OpusCodec.kt`): `apply_encoder_settings`, `nativeConfigureEncoder`, `nativeResetEncoder`, and `nativeResetDecoder` now return Opus status codes (`OPUS_OK == 0`); `nativeCreateEncoder` destroys and returns `0` if initial ctl fails; `OpusCodec` caches adaptive target values only on `0` and recreates handles if reset fails.
  - **Audio lock decoupling on Android** (`GatewayAudioBridge.kt`): `enqueueReorderEntry` now builds a `PendingDecodeOp` list inside `reorderLock` and runs Opus decode/FEC/PLC strictly after releasing `reorderLock` (mirroring iOS `UdpAudioBridge.swift`).
  - **Atomic `udpCipher` swap** (`GatewayForegroundService.kt`): `resetPairingAndPasscode()` and `startGateway()` publish the new `UdpAudioCipher` before closing the previous instance.
  - **Dead code cleanup** (`SmartNetworkManager.kt`): Removed unused `forcedHotspotPinUntilOtherNetwork`, `forcedHotspotUntilMs`, `isHotspotForcedPinned()`, and `FORCED_HOTSPOT_WAIT_MS`.
  - **Boot-time Hotspot safeguard** (`magisk/service.sh`, `ActualChecklistHelper.kt`): Sets `soft_ap_timeout_enabled 0` across `global`/`secure`/`system`, runs `cmd connectivity start-tethering wifi` at boot if not already tethered, and deduplicates `iw dev` interface lists with `sort -u`. (Note: Android does not expose a safe root setting to hide/disable the OS Quick Settings Hotspot tile without risky SystemUI/Xposed hooks, so instant receiver + monitor + boot-script enforcement remains the clean approach.)
- **`v3.2.0` (Build `42`)** — Ultra-low-latency call audio, Call-Only Hotspot Isolation (`TRRN_CALL_ISO`), and audit bug fixes:
  - **Call-Only Hotspot Isolation** (`SmartNetworkManager.kt`, `GatewayForegroundService.kt`): Automatically enables a dedicated `TRRN_CALL_ISO` `iptables`/`ip6tables` `FORWARD` DROP chain for Hotspot interfaces (`ap+`, `swlan+`, `softap+`, `wlan1`, vendor SAP/tether) when a call enters `RINGING`/`DIALING`/`ACTIVE`, stopping Android Wi-Fi & mobile-data forwarding over the Hotspot with zero interruption to local call traffic (`INPUT`/`OUTPUT` `:47800`/`:47804`) or Android VoLTE/IMS. Pauses heavy `su` root polling (`dumpsys wifi`, `iw dev`, `iptables`) and discovery beacons during active calls; removes `TRRN_CALL_ISO` and restores internet sharing immediately on call end/stop.
  - **Cut call delay end-to-end** (`GatewayAudioBridge.kt`, `GatewayForegroundService.kt`, `UdpAudioBridge.swift`, `OpusCodec.kt`, `Models.swift`):
    - Android: `udpTxQueue` `8 -> 4` (80 ms max), `uplinkQueue` `24 -> 12` (240 ms hard cap), `minTrackBuf` `6 -> 3` frames (60 ms), `minRecBuf` `4 -> 2` frames (40 ms), prebuffer `3–6 -> 2–3` frames (40–60 ms), max queue `12–22 -> 6–10` frames (120–200 ms), reorder cap `4–8 -> 2–4` slots (40–80 ms), faster priming (`poll(14L)`, `primeWaits >= 1`), quicker jitter decay (`0.03 -> 0.08`, cap `120 -> 60 ms`), responsive clock-drift drain (`err / 1200.0`, `0.996..1.004`, deadband `0.75`).
    - iOS: `PcmJitterRingBuffer` prebuffer `3–6 -> 2–4` frames (40–80 ms), max buffered `10–20 -> 5–10` frames (100–200 ms), reorder cap `4–8 -> 2–4` slots (40–80 ms), quicker jitter decay (`0.03 -> 0.08`, cap `120 -> 60 ms`), responsive clock-drift drain (`err / (frame * 600.0)`, `0.996..1.004`, deadband `0.75`), `preferredIOBufferDuration` `0.02 -> 0.01` (10 ms).
    - Both platforms: Lowered Opus complexity `6 -> 5` (`5 -> 4` under >=20% loss) so encoding stays snappy even on Concentus fallback / older CPUs.
  - **Audit bug fixes**:
    - Fixed `AdaptiveOpusController.worseningFast` on both Android (`OpusCodec.kt`) and iOS (`Models.swift`) by comparing `instLossPct - prevLossPct` *before* updating `smoothedLossPct`.
    - Added `@Volatile private var closed` guard in `OpusCodec.kt` so `encode`/`decode`/`decodeFec`/`decodeLossConcealment`/`reset` never resurrect native handles after `close()`; cached bitrate/loss/complexity only when applied; made `udpCipher` `@Volatile` and moved `udpCipher?.close()` in `onDestroy()` after stopping `audioBridge` and `udpTxThread`.
    - Fixed Hotspot retry storm & teardown race (`GatewayForegroundService.kt`, `SmartNetworkManager.kt`): ignored `WIFI_AP_STATE_DISABLING (10)`, moved `TETHER_STATE_CHANGED` interface check off the main thread, preserved `HOTSPOT_RETRY_COOLDOWN_MS` (2 s) on external off events, guarded `ensureLowLatencyWifiNow()` against duplicate threads, deduplicated `iw dev` interface names with `sort -u`, skipped redundant `toggleHotspot(true)` on remote `hotspot=false` when already active (`DeviceControlHelper.kt`), and removed dead 5 GHz state / unused `drainOrderedOpsLocked`.
- **`v3.1.0` (Build `41`)** — Native C `libopus` on Android, adaptive Opus bitrate/FEC, clock-drift compensation, dynamic Wi-Fi power-save disable, and permanently locked always-on Hotspot recovery:
  - **Native C `libopus 1.5.2` on Android (NDK)** (`trrn_opus_jni.c`, `NativeOpus.kt`, `OpusCodec.kt`, `.github/workflows/android-apk.yml`): Cross-compiles static `libopus.a` via CMake (`Unix Makefiles`, `-DOPUS_BUILD_SHARED_LIBRARY=OFF`) and links `libtrrn_opus.so` for both `arm64-v8a` and `armeabi-v7a` (`-Wl,-z,max-page-size=16384`, `intptr_t` pointer casts, byte-level LE PCM packing). `OpusCodec` uses `NativeOpus` automatically for zero-GC C encoding/decoding and falls back transparently to pure-Java `concentus` for JVM unit tests or missing ABIs. `UdpAudioCipher.close()` destroys native handles cleanly on pairing reset and `onDestroy()`.
  - **Adaptive Opus bitrate & FEC from live loss/jitter** (`OpusCodec.kt`, `TrrnProtocol.kt`, `GatewayAudioBridge.kt`, `GatewayForegroundService.kt`, `Models.swift`, `UdpAudioBridge.swift`, `TrrnProtocolTest.kt`): Added matching `AdaptiveOpusController` on Android and iOS scaling TX encoder targets smoothly between `36 kbps / 5% loss` (clean link), `30–32 kbps / 8–12%`, `26 kbps / 20%`, `22 kbps / 28%`, and `20 kbps / 35%` (complexity 5) with 1 s hysteresis and fast-worsening reaction (`>= 6%` loss spike). Wired outside locks to `updateAdaptiveOpus(...)`.
  - **Gentle clock-drift micro-resampling (±0.15%)** (`UdpAudioBridge.swift`, `GatewayAudioBridge.kt`): Added continuous fractional linear micro-resampling (`0.9985..1.0015`, deadband around target buffer depth, `< 2.6 cents` max pitch shift) so iPhone and Android audio clocks stay locked over long calls without hard buffer-trim clicks or underruns.
  - **Dynamic Wi-Fi & SoftAP power-save disable** (`SmartNetworkManager.kt`, `GatewayForegroundService.kt`, `ActualChecklistHelper.kt`): Replaced hardcoded `wlan0 ap0` with dynamic `iw dev` interface discovery + `ro.vendor.wifi.sap.interface` / `wifi.tethering.interface` + fallback list (`wlan0 wlan1 ap0 ap1 swlan0 softap0`) and `iwconfig` fallback; refreshes on startup, Hotspot restore, every 18 s, and immediately when a call enters `RINGING`/`DIALING`/`ACTIVE`.
  - **Always-on Hotspot locked ON (auto-restarts even when turned off manually)** (`SmartNetworkManager.kt`, `GatewayForegroundService.kt`, `DeviceControlHelper.kt`, `AppPreferences.kt`, `GatewayDashboardScreen.kt`): Removed the pause bypass and active-call skip for completely OFF hotspots; polls every 2 s (1.5 s when OFF, 1.2 s retry cooldown); registers `WIFI_AP_STATE_CHANGED` / `TETHER_STATE_CHANGED` receiver (`Context.RECEIVER_EXPORTED` on API 33+, cleaned up in `onDestroy()`) for instant manual-off detection and restore; refuses remote `hotspot=false` turn-off requests; and locks the Android dashboard switch ON.
- **`v3.0.9` (Build `40`)** — Live WhatsApp emojis in input box, smoother double-talk call audio, and Always-Ask SIM chooser:
  - **New WhatsApp HD emojis in the message input box** (`WhatsAppEmojiText.swift`, `SmsThreadViews.swift`): Replaced plain SwiftUI `TextField` with `WhatsAppEmojiComposerTextView` (`UITextView` + `WhatsAppEmojiTextAttachment` + `WhatsAppEmojiComposerController`), rendering typed/pasted/picked emojis as HD WhatsApp WebP sprites right inside the input box while keeping `$draft`, SMS sending, and Copy/Cut as standard Unicode text. Preserves caret position, IME composition (`markedTextRange`), 1–5 line auto-growth, and live cursor insert/backspace from `WhatsAppAndroidEmojiTray`.
  - **Smoother full-duplex / double-talk call audio** (`UdpAudioBridge.swift`, `Models.swift`, `OpusCodec.kt`, `GatewayAudioBridge.kt`): Eliminated stacked TX/RX clipping that triggered carrier double-talk ducking (iOS `PcmMicResampler` `2.2–4.2x -> 1.45–2.35x`, `gateFloor` `0.80 -> 0.94`; iOS `PcmJitterRingBuffer` `1.45–1.95x -> 1.15–1.48x`, `bassBoost` `0.24 -> 0.14`; Android uplink `VoiceBoostProcessor` capped at `125%` on iPhone-mic path while keeping downlink default `160%`). Moved iOS RX DSP outside `UnfairLock` via a pre-allocated `renderScratch` buffer, offloaded Opus/AES-GCM UDP sends onto a dedicated serial `txQueue` (`qos: .userInteractive`) so the CoreAudio mic tap never stalls, raised Opus on both sides to **`28 kbps` / complexity `6` / `20%` loss hint**, and widened Android uplink jitter/PLC tolerance (`uplinkQueue(24)`, `emptyPolls` re-prime `5 -> 8` / `160 ms`, PLC on poll 2).
  - **Always Ask SIM Before Calling** (`ActorClient.swift`, `PhoneViews.swift`, `PairingAndKeypadViews.swift`, `SmsThreadViews.swift`, `MessagesViews.swift`, `SettingsScreenView.swift`): Added persisted `askSimBeforeCall` (default `true`, toggle in Settings → Calls & Sounds), centralized `client.requestCall(_:preferredSimSlot:)` / `client.placeCall(_:simSlot:)` / `client.simDisplayName(for:)`, and a single root `.confirmationDialog` showing each callable SIM with its carrier name before placing any outgoing call (removing redundant duplicate call alerts in `SmsThreadViews` and `MessagesViews`).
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
