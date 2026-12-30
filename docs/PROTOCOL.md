# Simple Call (Trrn Relay) Wire Protocol Specification (v3.0.0)

Simple Call bridges a physical dual-SIM Android Gateway (`com.trrn.relay`) and a native iOS CallKit companion (`com.trrn.relay.actor`) over the Android phone's Hotspot bridge.

## 1. Transport & Discovery

| Layer | Transport | Port | Purpose |
| :--- | :--- | :--- | :--- |
| Discovery | mDNS / DNS-SD + UDP beacon | `5353` / `47805` | Advertises `_trrn._tcp` and sends `TRRN|<deviceId>|<ip>|<port>` presence beacons |
| Signaling | WebSocket (`ws://` Hotspot-only) + `SIG_ENC v1` | `47800` | ECDH P-256 handshake, encrypted AES-256-GCM auth, call control, SMS sync, recordings, controls |
| Audio | UDP (directional AES-256-GCM) | `47804` | Bidirectional 16 kHz 16-bit mono audio, 20 ms frames (Opus / IMA ADPCM / PCM) |
| Mirror | TCP (length-prefixed) | `47806` | Token-authenticated screen mirroring restricted to Hotspot clients |

### Hotspot-Only Enforcement
- Android rejects non-Hotspot peers on WebSocket (`:47800`), UDP audio (`:47804`), and screen mirror (`:47806`).

### mDNS TXT Records (`_trrn._tcp`)

- `id`: Unique Gateway device ID (`trrn-xxxxxxxx`)
- `ip`: Gateway Hotspot IPv4 address
- `udp`: UDP audio port (`47804`)
- `v`: Protocol version (`1`)
- `carrier`: Active SIM carrier name
- `hal`: Audio HAL status (`SUPPORTED`, `UNSUPPORTED_TELEPHONY_SINK`, `UNSUPPORTED_VOICE_CALL_SOURCE`, `NO_ROOT_PRIVILEGE`)

## 2. Pairing & Discovery Priority

```text
trrn://pair?id=<deviceId>&name=<deviceName>&ip=<lanIp>&port=47800&token=<authToken>&pin=<6digitPin>&v=1
```

Discovery priority on Terminal/iOS:
1. Remembered/known Gateway IPs + token (6-digit PIN disabled after binding)
2. UDP presence beacon (`:47805`) & mDNS `_trrn._tcp` discovery
3. Detected local Hotspot subnet gateway (`.1`) and same-subnet scan
4. Reconnect with exponential backoff: `1s, 2s, 4s, 8s, 16s, 30s` cap.

## 3. Encrypted WebSocket Signaling (`:47800`, `SIG_ENC v1`)

All post-`HELLO` signaling messages — including `AUTH`, `AUTH_OK`, calls, SMS/OTPs, contacts, call logs, Wi-Fi passwords, device controls, session tokens, and `udpSessionKey` — are encrypted inside AES-256-GCM envelopes using an ephemeral per-session ECDH P-256 handshake:

1. **Gateway -> Terminal (`HELLO`, plaintext)**:
   Includes `sigEncSupported: true`, `sigPubKey` (65-byte uncompressed X9.63 P-256 public key, Base64), and `sigSalt` (32 random bytes, Base64).
2. **Directional Key Derivation**:
   Both peers compute the ECDH shared secret and derive independent 256-bit AES keys:
   - Gateway → Terminal: `SHA-256(sharedSecret || ":sig-v1:" || salt || ":g2t")`
   - Terminal → Gateway: `SHA-256(sharedSecret || ":sig-v1:" || salt || ":t2g")`
3. **Terminal -> Gateway (`AUTH`, encrypted wrapper)**:
   Wrapper carries `type: "AUTH"`, `sigPubKey` (client X9.63 public key), `sigSeq: 0`, `encNonce` (random 12-byte Base64 nonce), and `encPayload` (AES-256-GCM ciphertext + 16-byte tag of the inner `AUTH` JSON, AAD = `"SIG_ENC:v1:t2g:<sigSeq>"`).
4. **All Subsequent Messages (`SIG_ENC`)**:
   Wrapped as `{ "type": "SIG_ENC", "sigSeq": <n>, "encNonce": "<b64>", "encPayload": "<b64>" }` with AAD = `"SIG_ENC:v1:<dir>:<sigSeq>"`.
   Strictly monotonic `sigSeq` replay checks run **after** GCM authentication succeeds. Plaintext messages received while encryption is active are dropped.

### Inner Signaling Message Types
- **Auth & Status**: `AUTH`, `AUTH_OK`, `AUTH_ERROR`, `HOST_STATUS`, `SET_VOICE_BOOST` (`100..200`, default `160`), `HEARTBEAT` (every 5s)
- **Call Control**: `DIAL`, `CALL_STATE` (`DIALING`, `RINGING`, `ACTIVE`, `ENDED`, `FAILED`), `AUDIO_START`, `AUDIO_STOP`, `HANGUP`, `ANSWER`, `REJECT`, `HOLD`, `DTMF`
- **Emergency Guard**: Rejects emergency numbers (`911`, `112`, `999`, `000`, `110`, `119`, etc.) with `ERROR { code: "EMERGENCY_NUMBER_BLOCKED" }`
- **Recordings**: `RECORD_START`, `RECORD_STOP`, `RECORDING_STATE`, `RECORDINGS_LIST`, `RECORDINGS_DATA`, `RECORDING_GET`, `RECORDING_FILE`, `RECORDING_DELETE`
- **SMS**: `SYNC_SMS`, `SMS_RECEIVED`, `SEND_SMS`, `SMS_SENT`, `SMS_DELETE`, `SMS_MARK_READ` (wire payloads remain standard Unicode text; WhatsApp-style emojis are rendered client-side on iOS)
- **Device Control & Wi-Fi**: `DEVICE_CONTROL` (`mobile_data`, `data_sim`, `hotspot`, `wifi`, `bluetooth`, `airplane_mode`, `flashlight`, `ringer_mode`, `find_phone`, `screen_lock`, `screen_wake`, `set_volume`), `DEVICE_STATE`, `WIFI_SCAN`, `WIFI_CONNECT`

## 4. UDP Audio Packet Format (`:47804`)

- **Payload**: 16,000 Hz, 1 channel (mono), signed 16-bit little-endian PCM, 20 ms per frame = **320 samples (640 bytes raw)**.
- **Header (12 bytes, big-endian)**:
  - Bytes `0..1`: Magic `0x5452` (`"TR"`)
  - Byte `2`: Protocol version (`0x01`)
  - Byte `3`: Flags:
    - `0x01` = AES-256-GCM encrypted raw PCM
    - `0x03` = AES-256-GCM encrypted IMA ADPCM (4:1 fallback)
    - `0x05` = AES-256-GCM encrypted Opus (RFC 6716 default)
  - Bytes `4..7`: `uint32` packet sequence number (checked against a **64-packet sliding replay window**)
  - Bytes `8..11`: `uint32` timestamp (ms)
- **Ciphertext & Directional Keys**:
  - Bytes `12..23`: 12-byte GCM nonce (Android uses random 4-byte session prefix + 8-byte monotonic counter; iOS uses random 96-bit `AES.GCM.Nonce()`)
  - Remaining bytes: AES-256-GCM ciphertext + 128-bit GCM auth tag (AAD = 12-byte header)
  - **Directional keys**:
    - Gateway → Terminal: `SHA-256("<udpSessionKey>:g2t")`
    - Terminal → Gateway: `SHA-256("<udpSessionKey>:t2g")`
  - Android and iOS must be updated together so `SIG_ENC v1` and directional audio keys match.
