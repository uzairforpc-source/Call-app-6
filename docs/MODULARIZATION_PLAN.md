# Safe Modularization Plan & Progress Tracker

This document tracks the phased, behavior-preserving split of Simple Call's largest source files.

**Status:** All 3 planned stages are **DONE**. `VirtualAudioRouter.kt` remains untouched for rooted call-audio safety.

---

## Ground Rules

- **Zero behavior or UI changes** during any split stage — pure file organization only.
- **One stage per GitHub push** so each CI run stays small, easy to review, and easy to revert.
- **Leave `VirtualAudioRouter.kt` untouched** (2,150 lines) for rooted call-audio routing safety.
- **Keep `SIG_ENC v1` intact** (`SignalingCipher.kt` / `SignalingCipher.swift` and all 132 matching `SignalingEnvelope` fields).
- **No web preview** — native Android (`app/`), iOS (`ios/SimpleCallActor/`), and Magisk (`magisk/`) codebase only.

---

## Signing Keystore

Android APK builds sign automatically with the exact original `app/signing/trrn-debug.p12` (alias `androiddebugkey`, password `android`, SHA-256 fingerprint `08:25:6F:CD:95:63:3D:71:63:45:82:64:DF:09:E2:A2:2D:80:47:9D:3B:4A:23:C3:4A:C8:80:85:FA:2D:E5:6D`), backed up in sync-safe base64 text at `app/signing/trrn-debug.p12.b64`. Both Gradle and CI automatically decode the `.b64` copy if the binary `.p12` is missing, and CI pins the exact SHA-256 fingerprint so remote in-place updates from the iPhone app never break.

---

## Stage Progress

### Stage 1 — iOS Phone & Chat Views (`DONE`)

Split `ios/SimpleCallActor/SimpleCallActor/PhoneViews.swift` (was 3,304 lines) verbatim into 5 focused files:

| File | Lines | Contents |
| :--- | ---: | :--- |
| `PhoneViews.swift` | 519 | `ActorRootView`, `IosReplyBubbleOverlay`, `IosUssdOverlay`, `AndroidSignalBarsView`, `ActorBottomTabBar` |
| `PairingAndKeypadViews.swift` | 475 | `IosPairingScreen`, `IosKeypadView`, `DialpadBackspaceButton` |
| `RecentsAndContactsViews.swift` | 183 | `IosRecentsView`, `IosContactsView` |
| `MessagesViews.swift` | 1,098 | `IosMessagesView`, `IosLockedChatsView`, thread row & animated lock helpers |
| `SmsThreadViews.swift` | 1,042 | `IosSmsThreadView`, `WhatsAppSmsBubbleContent`, `SmsDateFormatterHelper`, `SwipeToReplySmsRow` |

### Stage 2 — iOS Client Logic Extensions (`DONE`)

Split `ios/SimpleCallActor/SimpleCallActor/ActorClient.swift` (was 6,021 lines) verbatim using native `@MainActor extension ActorClient` files (still one single class, zero call-site changes):

| File | Lines | Contents |
| :--- | ---: | :--- |
| `ActorClient.swift` | 4,400 | Stored properties, lifecycle, `SIG_ENC v1` WebSocket handshake, discovery/reconnect, CallKit & live call controls, USSD, recordings, contacts, timers |
| `ActorClient+DiagnosticsAndMirror.swift` | 768 | Audio chip diagnostics, Wi-Fi/Hotspot tech report, live screen mirror & remote touch/keys, remote APK update (`.apk` / `.zip`) |
| `ActorClient+Messages.swift` | 610 | SMS sending/retry, deduplication, history merge, background thread cache rebuild, read/unread state |
| `ActorClient+DeviceControls.swift` | 265 | Device toggles, volume slider commands, Wi-Fi scan/connect/disconnect, Hotspot band/credentials/auto-join |

### Stage 3 — Android Gateway Service Helpers (`DONE`)

Extracted 3 focused helper modules from `app/src/main/java/com/trrn/relay/gateway/GatewayForegroundService.kt` (was 3,669 lines; now **3,308 lines**) with zero `AndroidManifest.xml`, ProGuard, or `VirtualAudioRouter.kt` changes:

| File | Lines | Contents |
| :--- | ---: | :--- |
| `GatewayEnvelopeBuilder.kt` | 111 | Pure stateless `HOST_STATUS` / `DEVICE_STATE` builders and Hotspot interface classification |
| `GatewayNotificationHelper.kt` | 141 | Notification channels, foreground service notification, 2.2s incoming-call ACK watchdog, local fallback ring |
| `GatewayUssdHelper.kt` | 290 | Single-shot & interactive USSD lifecycle, timeouts, and cancellation tracking |

**Explicitly untouched:** `app/src/main/java/com/trrn/relay/gateway/VirtualAudioRouter.kt` (2,150 lines).

---

## Earlier Modular Additions

- `app/src/main/java/com/trrn/relay/protocol/SignalingCipher.kt` & `ios/SimpleCallActor/SimpleCallActor/SignalingCipher.swift` — `SIG_ENC v1` ECDH P-256 + directional AES-256-GCM.
- `app/src/main/java/com/trrn/relay/gateway/GatewayRestartReceiver.kt` & `GatewayWatchdogJobService.kt` — swipe-away survival and persisted 15-minute watchdog.
- `ios/SimpleCallActor/SimpleCallActor/WhatsAppEmojiText.swift` + compressed `whatsapp_emoji_sheet.webp` (4092x3696 exact WhatsApp-for-Android 64x64 HD WebP sprite sheet, ~4.47 MB) and `whatsapp_emoji_catalog.json`.
- `app/proguard-rules.pro` — ProGuard keep rules for release builds.
