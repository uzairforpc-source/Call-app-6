import Foundation
import Combine
import Darwin
import Network
import AVFoundation
#if canImport(AVFAudio)
import AVFAudio
#endif
import AudioToolbox
import UIKit
import Contacts
import CryptoKit
import Security
import LocalAuthentication
import os
#if canImport(ActivityKit)
import ActivityKit
#endif
#if canImport(NetworkExtension)
import NetworkExtension
#endif

enum PeerConfigKeychain {
    private static let service = "com.trrn.relay.actor.pairing"
    private static let configAccount = "saved_peer_config"
    private static let tokenAccount = "actor_bound_token"
    private static let deviceIdAccount = "actor_device_id"

    @discardableResult
    static func saveString(_ value: String, account: String) -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: data
        ]
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    static func loadString(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func savePeerConfig(_ json: String) {
        guard !json.isEmpty else { return }
        saveString(json, account: configAccount)
    }

    static func loadPeerConfig() -> SavedPeerConfig? {
        guard let raw = loadString(account: configAccount),
              let data = raw.data(using: .utf8),
              let cfg = try? JSONDecoder().decode(SavedPeerConfig.self, from: data),
              !cfg.authToken.isEmpty else {
            return nil
        }
        return cfg
    }

    static func clearPeerConfig() {
        delete(account: configAccount)
        delete(account: tokenAccount)
    }

    @discardableResult
    static func saveBoundToken(_ token: String) -> Bool {
        guard !token.isEmpty else { return false }
        return saveString(token, account: tokenAccount)
    }

    static func loadBoundToken() -> String? {
        if let raw = loadString(account: tokenAccount), !raw.isEmpty {
            return raw
        }
        if let cfg = loadPeerConfig(), !cfg.authToken.isEmpty {
            _ = saveString(cfg.authToken, account: tokenAccount)
            return cfg.authToken
        }
        return nil
    }

    static func clearBoundToken() {
        delete(account: tokenAccount)
    }

    static func saveDeviceId(_ id: String) {
        guard !id.isEmpty else { return }
        saveString(id, account: deviceIdAccount)
    }

    static func loadDeviceId() -> String? {
        loadString(account: deviceIdAccount)
    }
}

enum CallHaptics {
    static var isEnabled: Bool = true

    static func dialStarted() {
        guard isEnabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func callConnected() {
        guard isEnabled else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            guard isEnabled else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    static func callEnded() {
        guard isEnabled else { return }
        let gen = UIImpactFeedbackGenerator(style: .medium)
        gen.impactOccurred()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
            guard isEnabled else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    static func callFailed() {
        guard isEnabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    static func controlTap() {
        guard isEnabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }
}

enum ActorStorageKeys {
    static let deviceId = "actor_device_id"
    static let boundHostIp = "actor_bound_ip"
    static let boundToken = "actor_bound_token"
    static let isBound = "actor_is_bound"
    static let recents = "actor_recents_json"
    static let contacts = "actor_contacts_json"
    static let contactsSyncedOnce = "actor_contacts_synced_once"
    static let sms = "actor_sms_json"
    static let seenSmsKeys = "actor_seen_sms_keys"
    static let hasEverSyncedSms = "actor_has_ever_synced_sms"
    static let lastSyncedSmsTs = "actor_last_synced_sms_ts"
    static let lastSyncedCallLogTs = "actor_last_synced_call_log_ts"
    static let simSlot = "actor_selected_sim"
    static let askSimBeforeCall = "actor_ask_sim_before_call"
    static let aecEnabled = "actor_aec_enabled"
    static let micBoostEnabled = "actor_mic_boost_enabled"
    static let voiceBoostPercent = "actor_voice_boost_percent"
    static let callHapticsEnabled = "actor_call_haptics_enabled"
    static let vibrateForIncomingCall = "actor_vibrate_incoming_call"
    static let incomingVibratePattern = "actor_incoming_vibrate_pattern"
    static let ringtonePreset = "actor_ringtone_preset"
    static let customRingtoneFileName = "actor_custom_ringtone_file"
    static let customRingtoneDisplayName = "actor_custom_ringtone_name"
    static let smsTonePreset = "actor_sms_tone_preset"
    static let vibrateForIncomingSms = "actor_vibrate_incoming_sms"
    static let callKitEnabled = "actor_callkit_enabled"
    static let keepAliveWhileLocked = "actor_keep_alive_locked"
    static let autoCopyOtp = "actor_auto_copy_otp"
    static let badgeMode = "actor_badge_mode"
    static let unreadSmsCount = "actor_unread_sms_count"
    static let knownAddresses = "actor_known_addresses"
    static let peerDeviceId = "actor_peer_device_id"
    static let peerDeviceName = "actor_peer_device_name"
    static let blockedNumbers = "actor_blocked_numbers"
    static let pinnedThreads = "actor_pinned_threads"
    static let lockedThreads = "actor_locked_threads"
    static let lastReadByThread = "actor_last_read_by_thread"
    static let manuallyUnreadThreads = "actor_manually_unread_threads"
    static let pinnedMessagesByThread = "actor_pinned_messages_by_thread"
    static let dataLiveActivityEnabled = "actor_data_live_activity"
    static let androidHotspotSsid = "actor_android_hotspot_ssid"
    static let androidHotspotPassword = "actor_android_hotspot_pass"
    static let autoJoinHotspot = "actor_auto_join_hotspot"
    static let appThemeMode = "actor_app_theme_mode"
    static let appAccentTheme = "actor_app_accent_theme"
}

struct PendingCallPrompt: Identifiable, Equatable {
    let id = UUID()
    let number: String
    let displayName: String
    let suggestedSlot: Int
}

@MainActor
final class ActorClient: ObservableObject {
    @Published var isBound: Bool = false
    @Published var connectionState: ActorConnectionState = .searching
    @Published var statusDetail: String = "Looking for your Actual phone on its Hotspot..."
    @Published var errorBanner: String? = nil

    @Published var callState: RemoteCallState = .idle
    @Published var callDirection: String = "out" // "in" or "out"
    @Published var activeNumber: String = ""
    @Published var callDurationSec: Int = 0
    @Published var muted: Bool = false
    @Published var speakerOn: Bool = false
    @Published var aecEnabled: Bool = true
    @Published var micBoostEnabled: Bool = true
    @Published var voiceBoostPercent: Int = 160
    @Published var callHapticsEnabled: Bool = true
    @Published var vibrateForIncomingCall: Bool = true
    @Published var incomingVibratePattern: IncomingVibratePattern = .longCall
    @Published var ringtonePreset: RingtonePreset = .systemDefault
    @Published var customRingtoneFileName: String? = nil
    @Published var customRingtoneDisplayName: String? = nil
    @Published var smsTonePreset: SmsTonePreset = .glass
    @Published var vibrateForIncomingSms: Bool = true
    @Published var soundStatusMessage: String? = nil
    @Published var isPreviewingRingtone: Bool = false
    @Published var audioStatusNote: String? = nil
    @Published var ussdSession: UssdSessionState? = nil

    @Published var simSlots: [SimSlotInfo] = SimSlotInfo.defaults
    @Published var selectedSimSlot: Int = 0
    @Published var askSimBeforeCall: Bool = true
    @Published var pendingCallSimPrompt: PendingCallPrompt? = nil
    @Published var recents: [RecentCallEntry] = []
    @Published var contacts: [ContactEntry] = []
    @Published var smsMessages: [SmsMessageEntry] = []
    @Published var threadsByKey: [String: [SmsMessageEntry]] = [:]
    @Published var parsedQuotesById: [String: ParsedQuotedSms] = [:]
    @Published var quotedOriginById: [String: QuotedOriginRef] = [:]
    @Published var contactStatusMessage: String? = nil
    @Published var unreadMessagesCount: Int = 0
    @Published var missedCallsCount: Int = 0
    @Published var requestedTab: Int? = nil
    @Published var requestedOpenWifiPicker: Bool = false
    @Published var requestedCompose: Bool = false
    @Published var requestedOtpFilter: Bool = false
    @Published var requestedThreadAddress: String? = nil
    @Published var requestedOpenLockedChats: Bool = false
    @Published var pendingLockedThreadAddress: String? = nil
    @Published var latestOtp: DetectedOtp? = nil
    @Published var activeReplyBubble: IncomingReplyBubble? = nil
    var activeThreadKey: String? = nil
    var smsMutationEpoch: UInt64 = 0
    var smsCacheEpoch: UInt64 = 0
    var smsCacheTask: Task<Void, Never>?

    @Published var callKitEnabled: Bool = true
    @Published var keepAliveWhileLocked: Bool = true
    @Published var autoCopyOtp: Bool = true
    @Published var badgeMode: AppBadgeMode = .combined
    @Published var appThemeMode: AppThemeMode = .system
    @Published var appAccentTheme: AppAccentTheme = .green
    @Published var isDialCooldown: Bool = false

    @Published var discoveredHostIp: String? = nil
    @Published var manualHostIp: String = ""
    @Published var knownHostAddresses: [String] = []
    @Published var peerDeviceName: String = "Actual Phone"
    @Published var peerDeviceId: String = ""
    @Published var configStatusMessage: String? = nil

    @Published var isSocketAlive: Bool = false
    @Published var isOnHold: Bool = false
    @Published var waitingNumber: String? = nil
    @Published var waitingRequestId: String? = nil
    @Published var isRecording: Bool = false
    @Published var isCallMinimized: Bool = false
    @Published var isRingerSilenced: Bool = false
    @Published var recordings: [CallRecordingEntry] = []
    @Published var localRecordings: [LocalCallRecording] = []
    @Published var playingRecordingURL: URL? = nil
    @Published var downloadingRecordingId: String? = nil
    @Published var downloadedRecordingURLs: [String: URL] = [:]
    @Published var recordingStatusMessage: String? = nil
    @Published var blockedNumbers: [String] = []
    @Published var pinnedThreadKeys: [String] = []
    @Published var lockedThreadKeys: [String] = []
    @Published var isLockedChatsUnlocked: Bool = false
    @Published var lastReadTimestampByThread: [String: Int64] = [:]
    @Published var manuallyUnreadThreadKeys: Set<String> = []
    @Published var pinnedMessageIdsByThread: [String: String] = [:]
    @Published var micPermissionDenied: Bool = false
    @Published var activeAudioCodec: String = "opus"
    @Published var securityHardened: Bool = true
    @Published var remoteDeviceState: RemoteDeviceState = RemoteDeviceState()
    @Published var deviceControlBusy: Bool = false
    @Published var dataLiveActivityEnabled: Bool = false
    @Published var mirrorFrame: UIImage? = nil
    @Published var mirrorActive: Bool = false
    @Published var mirrorUsingH264: Bool = false
    @Published var mirrorPort: UInt16 = ActorConstants.mirrorPort
    @Published var mirrorQuality: String = "ultra"
    @Published var mirrorResolution: CGSize = CGSize(width: 1080, height: 2400)
    @Published var mirrorFps: Double = 0
    @Published var mirrorStatusMessage: String? = nil
    @Published var androidHotspotSsid: String = ""
    @Published var androidHotspotPassword: String = ""
    @Published var autoJoinHotspotEnabled: Bool = true
    @Published var peerAppVersionName: String = ""
    @Published var peerAppVersionCode: Int64 = 0
    @Published var apkUploadInProgress: Bool = false
    @Published var apkUploadProgress: Double = 0
    @Published var apkUpdateStatus: String? = nil
    @Published var apkUpdateError: Bool = false
    @Published var stagedApkUpdate: StagedApkUpdateInfo? = nil
    @Published var audioChipIdleSnapshot: AudioChipSnapshot? = nil
    @Published var audioChipInCallSnapshot: AudioChipSnapshot? = nil
    @Published var audioChipFetching: Bool = false
    @Published var audioChipFetchProgress: Double = 0
    @Published var audioChipStatusMessage: String? = nil
    @Published var audioChipError: Bool = false
    @Published var audioChipPromptDuringCall: Bool = false
    @Published var wifiTechFetching: Bool = false
    @Published var wifiTechFetchProgress: Double = 0
    @Published var wifiTechReportText: String? = nil
    @Published var wifiTechReportBytes: Int = 0
    @Published var wifiTechReportModel: String = ""
    @Published var wifiTechStatusMessage: String? = nil
    @Published var wifiTechError: Bool = false
    var mirrorFrameTimestamps: [CFAbsoluteTime] = []
    var mirrorHighestDecodedSeq: UInt32 = 0
    var mirrorLatestIncomingSeq: UInt32 = 0
    let mirrorDecodeQueue = DispatchQueue(label: "com.trrn.relay.mirror.decode", qos: .userInteractive)
    let mirrorTcpQueue = DispatchQueue(label: "com.trrn.relay.mirror.tcp", qos: .userInteractive)
    var mirrorTcpConn: NWConnection? = nil
    let mirrorTcpBuffer = MirrorTcpFrameBuffer()
    var mirrorTcpConnected = false
    let mirrorSeqLock = UnfairLock()
    var pendingControlOverrides: [String: (reqId: String, expiresAt: Date)] = [:]
    var lastHotspotJoinAttemptAt: Date = .distantPast
    var pendingHotspotJoinWhenActive: Bool = false
    var isJoiningHotspot: Bool = false
    var apkUploadTask: Task<Void, Never>? = nil
    var audioChipActiveRequestId: String? = nil
    var audioChipChunkBuffer: [Int: String] = [:]
    var audioChipTimeoutTask: Task<Void, Never>? = nil
    var wifiTechActiveRequestId: String? = nil
    var wifiTechChunkBuffer: [Int: String] = [:]
    var wifiTechTimeoutTask: Task<Void, Never>? = nil

    var isInCall: Bool {
        callState == .dialing || callState == .ringing || callState == .active
    }

    var isIncomingRinging: Bool {
        callState == .ringing && callDirection == "in"
    }

    var canPlaceCalls: Bool {
        isBound &&
        connectionState == .connected &&
        isSocketAlive &&
        callState == .idle &&
        !isDialCooldown &&
        !pendingHangupOnReconnect
    }

    let deviceId: String
    var webSocketTask: URLSessionWebSocketTask?
    private var signalingCipher: SignalingCipher?
    private var pendingAuth: (token: String?, pin: String?)?
    private let urlSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        // NEVER set a short timeoutIntervalForResource on a WebSocket URLSession — it kills live sockets!
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 60 * 60 * 24 * 7
        cfg.waitsForConnectivity = false
        cfg.networkServiceType = .responsiveData
        cfg.multipathServiceType = .none
        cfg.shouldUseExtendedBackgroundIdleMode = true
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()
    private var beaconListener: UdpBeaconListener?
    private var discoveryProbeTask: Task<Void, Never>?
    private var connectWatchdogTask: Task<Void, Never>?
    private var connectStartedAt: Date = Date.distantPast
    private var failedHostCooldown: [String: Date] = [:]
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String = ""
    private var heartbeatTask: Task<Void, Never>?
    private var autoSyncTask: Task<Void, Never>?
    private var durationTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var audioBridge: IosUdpAudioBridge?
    private let callKit = CallKitManager.shared
    var activeSessionToken: String?
    private var activeHostAddress: String?
    private var activeRequestId: String?
    private var activeUssdRequestId: String?
    private var cancelledUssdRequestIds: Set<String> = []
    private var ussdTimeoutTask: Task<Void, Never>?
    private var dialCooldownTask: Task<Void, Never>?
    private var hangupRetryTask: Task<Void, Never>?
    private var hangupClearTask: Task<Void, Never>?
    @Published var pendingHangupOnReconnect: Bool = false
    private var pendingHangupRequestId: String?
    private var callStartedAt: Date = Date.distantPast
    private var didBuzzForCall: Bool = false
    private var lastHangupAt: Date = Date.distantPast
    private var lastCallEndedAt: Date = Date.distantPast
    private var lastDialNumber: String = ""
    private var lastDialAt: Date = Date.distantPast
    private var reconnectAttempt: Int = 0
    private var pendingPasscode: String?
    var isManualUnpair: Bool = false
    private var lastServerResponseAt: Date = Date.distantPast
    private var lastWifiIp: String = ""
    private var consecutiveHeartbeatFailures: Int = 0
    private var activeAudioBridgePort: UInt16? = nil
    private var lastFullSyncAt: Date = .distantPast
    var smsPersistTask: Task<Void, Never>?
    private var contactsPersistTask: Task<Void, Never>?
    private var recentsPersistTask: Task<Void, Never>?

    private var replyBubbleDismissTask: Task<Void, Never>?
    private var lastWidgetSnapshot: WidgetMessagesSnapshot? = nil
    private var lastControlWidgetSnapshot: WidgetControlSnapshot? = nil
    private var controlCommandObserver: NSObjectProtocol? = nil
    private var controlStateObserver: NSObjectProtocol? = nil
    var seenSmsKeys: Set<String> = []
    var seenSmsKeyOrder: [String] = []
    var hasEverSyncedSms: Bool = false
    private var hasSyncedContactsOnce: Bool = false
    private var pendingManualContactUpdate: Bool = false
    private var pendingPostCallSync: Bool = false
    private var lastSyncedSmsTimestamp: Int64 = 0
    private var lastSyncedCallLogTimestamp: Int64 = 0
    var seenSmsPersistTask: Task<Void, Never>?
    private var recordingPlayer: AVAudioPlayer? = nil
    private var pendingRecordingMetaById: [String: (number: String, direction: String)] = [:]
    private var autoDownloadRecordingQueue: [String] = []

    let defaults = UserDefaults.standard
    typealias Keys = ActorStorageKeys

    init() {
        if let existing = defaults.string(forKey: Keys.deviceId), !existing.isEmpty {
            self.deviceId = existing
            PeerConfigKeychain.saveDeviceId(existing)
        } else if let kcId = PeerConfigKeychain.loadDeviceId(), !kcId.isEmpty {
            defaults.set(kcId, forKey: Keys.deviceId)
            self.deviceId = kcId
        } else {
            let created = "ios-\(UUID().uuidString.prefix(8))"
            defaults.set(created, forKey: Keys.deviceId)
            PeerConfigKeychain.saveDeviceId(created)
            self.deviceId = created
        }

        var boundFlag = defaults.bool(forKey: Keys.isBound)
        var savedToken = PeerConfigKeychain.loadBoundToken() ?? ""
        // One-time migration: move legacy plaintext UserDefaults token into Keychain and only delete once saved
        if let legacyToken = defaults.string(forKey: Keys.boundToken), !legacyToken.isEmpty {
            if savedToken.isEmpty {
                savedToken = legacyToken
                if PeerConfigKeychain.saveBoundToken(legacyToken) {
                    defaults.removeObject(forKey: Keys.boundToken)
                }
            } else {
                defaults.removeObject(forKey: Keys.boundToken)
            }
        }
        var savedHost = defaults.string(forKey: Keys.boundHostIp)
        var savedKnown = defaults.stringArray(forKey: Keys.knownAddresses) ?? []
        var savedPeerId = defaults.string(forKey: Keys.peerDeviceId) ?? ""
        var savedPeerName = defaults.string(forKey: Keys.peerDeviceName) ?? "Actual Phone"

        // Automatically recover pairing from iOS Keychain if app was reinstalled cleanly
        if (!boundFlag || savedToken.isEmpty), let kc = PeerConfigKeychain.loadPeerConfig() {
            boundFlag = true
            savedToken = kc.authToken
            savedPeerId = kc.deviceId
            savedPeerName = kc.deviceName.isEmpty ? "Actual Phone" : kc.deviceName
            savedKnown = kc.knownAddresses
            savedHost = savedKnown.first ?? savedHost
            defaults.set(true, forKey: Keys.isBound)
            if PeerConfigKeychain.saveBoundToken(savedToken) {
                defaults.removeObject(forKey: Keys.boundToken)
            }
            defaults.set(savedPeerId, forKey: Keys.peerDeviceId)
            defaults.set(savedPeerName, forKey: Keys.peerDeviceName)
            defaults.set(savedKnown, forKey: Keys.knownAddresses)
            if let savedHost, !savedHost.isEmpty {
                defaults.set(savedHost, forKey: Keys.boundHostIp)
            }
            self.configStatusMessage = "Restored pairing automatically from iPhone Keychain."
        }

        self.isBound = boundFlag
        self.discoveredHostIp = savedHost
        self.manualHostIp = savedHost ?? ""
        self.knownHostAddresses = savedKnown
        self.peerDeviceId = savedPeerId
        self.peerDeviceName = savedPeerName
        self.selectedSimSlot = defaults.integer(forKey: Keys.simSlot)
        if defaults.object(forKey: Keys.askSimBeforeCall) != nil {
            self.askSimBeforeCall = defaults.bool(forKey: Keys.askSimBeforeCall)
        } else {
            self.askSimBeforeCall = true
        }
        self.blockedNumbers = defaults.stringArray(forKey: Keys.blockedNumbers) ?? []
        self.pinnedThreadKeys = defaults.stringArray(forKey: Keys.pinnedThreads) ?? []
        self.lockedThreadKeys = defaults.stringArray(forKey: Keys.lockedThreads) ?? []
        self.isLockedChatsUnlocked = false
        if let rawLastRead = defaults.dictionary(forKey: Keys.lastReadByThread) as? [String: NSNumber] {
            var mapped: [String: Int64] = [:]
            for (k, v) in rawLastRead { mapped[k] = v.int64Value }
            self.lastReadTimestampByThread = mapped
        }
        if let rawUnread = defaults.stringArray(forKey: Keys.manuallyUnreadThreads) {
            self.manuallyUnreadThreadKeys = Set(rawUnread)
        }
        if let rawPins = defaults.dictionary(forKey: Keys.pinnedMessagesByThread) as? [String: String] {
            self.pinnedMessageIdsByThread = rawPins
        }
        if defaults.object(forKey: Keys.dataLiveActivityEnabled) != nil {
            self.dataLiveActivityEnabled = defaults.bool(forKey: Keys.dataLiveActivityEnabled)
        } else {
            self.dataLiveActivityEnabled = false
        }
        // Built-in always-on defaults (redundant UI toggles removed for cleaner Settings)
        self.aecEnabled = true
        if defaults.object(forKey: Keys.micBoostEnabled) != nil {
            self.micBoostEnabled = defaults.bool(forKey: Keys.micBoostEnabled)
        }
        if defaults.object(forKey: Keys.voiceBoostPercent) != nil {
            let storedBoost = defaults.integer(forKey: Keys.voiceBoostPercent)
            self.voiceBoostPercent = min(max(storedBoost, 100), 200)
        }
        self.callHapticsEnabled = true
        CallHaptics.isEnabled = true
        if defaults.object(forKey: Keys.vibrateForIncomingCall) != nil {
            self.vibrateForIncomingCall = defaults.bool(forKey: Keys.vibrateForIncomingCall)
        }
        if let rawPat = defaults.string(forKey: Keys.incomingVibratePattern),
           let pat = IncomingVibratePattern(rawValue: rawPat) {
            self.incomingVibratePattern = pat
        }
        if let rawRing = defaults.string(forKey: Keys.ringtonePreset),
           let preset = RingtonePreset(rawValue: rawRing) {
            self.ringtonePreset = preset
        }
        self.customRingtoneFileName = defaults.string(forKey: Keys.customRingtoneFileName)
        self.customRingtoneDisplayName = defaults.string(forKey: Keys.customRingtoneDisplayName)
        if self.ringtonePreset == .custom && !NotificationHelper.shared.customRingtoneExists(fileName: self.customRingtoneFileName) {
            self.ringtonePreset = .systemDefault
            self.customRingtoneFileName = nil
            self.customRingtoneDisplayName = nil
        }
        if let rawSms = defaults.string(forKey: Keys.smsTonePreset),
           let smsPreset = SmsTonePreset(rawValue: rawSms) {
            self.smsTonePreset = smsPreset
        }
        if defaults.object(forKey: Keys.vibrateForIncomingSms) != nil {
            self.vibrateForIncomingSms = defaults.bool(forKey: Keys.vibrateForIncomingSms)
        }
        self.callKitEnabled = true
        if defaults.object(forKey: Keys.keepAliveWhileLocked) != nil {
            self.keepAliveWhileLocked = defaults.bool(forKey: Keys.keepAliveWhileLocked)
        } else {
            self.keepAliveWhileLocked = true
        }
        self.autoCopyOtp = true
        if let rawMode = defaults.string(forKey: Keys.badgeMode),
           let mode = AppBadgeMode(rawValue: rawMode) {
            self.badgeMode = mode
        }
        if let rawTheme = defaults.string(forKey: Keys.appThemeMode),
           let theme = AppThemeMode(rawValue: rawTheme) {
            self.appThemeMode = theme
        }
        if let rawAccent = defaults.string(forKey: Keys.appAccentTheme),
           let accent = AppAccentTheme(rawValue: rawAccent) {
            self.appAccentTheme = accent
        }
        self.androidHotspotSsid = defaults.string(forKey: Keys.androidHotspotSsid) ?? ""
        self.androidHotspotPassword = defaults.string(forKey: Keys.androidHotspotPassword) ?? ""
        self.autoJoinHotspotEnabled = true
        self.refreshLocalRecordings()
        self.unreadMessagesCount = defaults.integer(forKey: Keys.unreadSmsCount)
        if let raw = defaults.data(forKey: Keys.recents),
           let decoded = try? JSONDecoder().decode([RecentCallEntry].self, from: raw) {
            self.recents = decoded
        }
        if let raw = defaults.data(forKey: Keys.contacts),
           let decoded = try? JSONDecoder().decode([ContactEntry].self, from: raw) {
            self.contacts = decoded
        }
        self.hasSyncedContactsOnce = defaults.bool(forKey: Keys.contactsSyncedOnce) || !self.contacts.isEmpty
        if !self.contacts.isEmpty && !defaults.bool(forKey: Keys.contactsSyncedOnce) {
            defaults.set(true, forKey: Keys.contactsSyncedOnce)
        }
        let loadedSms = SmsLocalStore.load(legacyDefaults: defaults, legacyKey: Keys.sms)
        if !loadedSms.isEmpty {
            self.smsMessages = loadedSms.sorted(by: Self.smsOrderLess)
            self.rebuildSmsCachesInBackground(immediate: true)
        }
        if let savedSmsTs = defaults.object(forKey: Keys.lastSyncedSmsTs) as? NSNumber {
            self.lastSyncedSmsTimestamp = savedSmsTs.int64Value
        }
        if let maxLocalSmsTs = self.smsMessages.map(\.timestamp).max(), maxLocalSmsTs > self.lastSyncedSmsTimestamp {
            self.lastSyncedSmsTimestamp = maxLocalSmsTs
        }
        if let savedLogTs = defaults.object(forKey: Keys.lastSyncedCallLogTs) as? NSNumber {
            self.lastSyncedCallLogTimestamp = savedLogTs.int64Value
        }
        if let maxLocalLogTs = self.recents.compactMap(\.timestampMs).max(), maxLocalLogTs > self.lastSyncedCallLogTimestamp {
            self.lastSyncedCallLogTimestamp = maxLocalLogTs
        }
        self.hasEverSyncedSms = defaults.bool(forKey: Keys.hasEverSyncedSms)
        let savedSeen = defaults.stringArray(forKey: Keys.seenSmsKeys) ?? []
        self.seenSmsKeyOrder = savedSeen
        self.seenSmsKeys = Set(savedSeen)
        // Upgrade safety: seed seen keys from existing history so old messages never flood notifications
        if !self.hasEverSyncedSms && !self.smsMessages.isEmpty {
            for msg in self.smsMessages {
                let keys = Self.smsSeenLookupKeys(for: msg)
                if self.seenSmsKeys.insert(keys.id).inserted {
                    self.seenSmsKeyOrder.append(keys.id)
                }
                if self.seenSmsKeys.insert(keys.bucket).inserted {
                    self.seenSmsKeyOrder.append(keys.bucket)
                }
            }
            if self.seenSmsKeyOrder.count > 4000 {
                let dropped = self.seenSmsKeyOrder.count - 4000
                self.seenSmsKeyOrder.removeFirst(dropped)
                self.seenSmsKeys = Set(self.seenSmsKeyOrder)
            }
            self.hasEverSyncedSms = true
            defaults.set(true, forKey: Keys.hasEverSyncedSms)
            defaults.set(self.seenSmsKeyOrder, forKey: Keys.seenSmsKeys)
        }
        // Upgrade safety: seed per-thread read cursor once if never saved so existing history isn't all highlighted unread
        if defaults.object(forKey: Keys.lastReadByThread) == nil && !self.smsMessages.isEmpty {
            var seeded: [String: Int64] = [:]
            for msg in self.smsMessages where msg.direction != "out" {
                let key = Self.threadMatchKey(msg.address)
                guard !key.isEmpty else { continue }
                if msg.timestamp > (seeded[key] ?? 0) {
                    seeded[key] = msg.timestamp
                }
            }
            self.lastReadTimestampByThread = seeded
            persistLastReadByThread()
        }
        self.micPermissionDenied = Self.isMicPermissionDenied()
        recomputeUnreadMessagesCount(syncBadge: false)

        configureNotifications()
        startNetworkPathMonitor()
        startDiscovery()
    }

    nonisolated static func isMicPermissionGranted() -> Bool {
        if #available(iOS 17.0, *) {
            return AVAudioApplication.shared.recordPermission == .granted
        }
        return AVAudioSession.sharedInstance().recordPermission == .granted
    }

    nonisolated static func isMicPermissionDenied() -> Bool {
        if #available(iOS 17.0, *) {
            return AVAudioApplication.shared.recordPermission == .denied
        }
        return AVAudioSession.sharedInstance().recordPermission == .denied
    }

    func ensureMicrophonePermission(completion: ((Bool) -> Void)? = nil) {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:
                micPermissionDenied = false
                completion?(true)
            case .denied:
                micPermissionDenied = true
                completion?(false)
            case .undetermined:
                AVAudioApplication.requestRecordPermission { [weak self] granted in
                    DispatchQueue.main.async {
                        self?.micPermissionDenied = !granted
                        completion?(granted)
                    }
                }
            @unknown default:
                micPermissionDenied = true
                completion?(false)
            }
            return
        }
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            micPermissionDenied = false
            completion?(true)
        case .denied:
            micPermissionDenied = true
            completion?(false)
        case .undetermined:
            session.requestRecordPermission { [weak self] granted in
                DispatchQueue.main.async {
                    self?.micPermissionDenied = !granted
                    completion?(granted)
                }
            }
        @unknown default:
            micPermissionDenied = true
            completion?(false)
        }
    }

    private func configureNotifications() {
        let helper = NotificationHelper.shared
        helper.configure()
        applyRingtoneToCallKit()
        helper.onAnswerFromNotification = { [weak self] in
            Task { @MainActor in self?.answerIncomingCall() }
        }
        helper.onDeclineFromNotification = { [weak self] in
            Task { @MainActor in self?.rejectIncomingCall() }
        }
        helper.onReplySms = { [weak self] address, body, slot in
            Task { @MainActor in self?.sendSms(to: address, body: body, simSlot: slot) }
        }
        helper.onOpenMessages = { [weak self] address in
            Task { @MainActor in
                guard let self else { return }
                self.requestedTab = 3
                if let address, !address.isEmpty {
                    if self.isThreadLocked(address: address) {
                        self.pendingLockedThreadAddress = address
                        self.requestedOpenLockedChats = true
                    } else {
                        self.requestedThreadAddress = address
                    }
                }
            }
        }
        helper.onOpenRecents = { [weak self] in
            Task { @MainActor in self?.requestedTab = 0 }
        }
        helper.onOpenCall = { [weak self] in
            Task { @MainActor in self?.isCallMinimized = false }
        }
        helper.onVolumeSilence = { [weak self] in
            Task { @MainActor in self?.silenceIncomingRinger(notifyPeer: true) }
        }

        callKit.onAnswerCall = { [weak self] _ in
            guard let self else { return }
            self.answerIncomingCall(fromCallKit: true)
        }
        callKit.onEndCall = { [weak self] _ in
            guard let self else { return }
            if self.callState == .ringing && self.callDirection == "in" {
                self.rejectIncomingCall(fromCallKit: true)
            } else if self.callState != .idle {
                self.hangupCall(bypassDebounce: true, fromCallKit: true)
            }
        }
        callKit.onSetMuted = { [weak self] _, isMuted in
            guard let self else { return }
            self.muted = isMuted
            self.audioBridge?.setMuted(isMuted)
        }
        callKit.onSetHeld = { [weak self] _, isHeld in
            guard let self else { return }
            self.setHold(isHeld)
        }
        callKit.onSendDtmf = { [weak self] _, digits in
            guard let self else { return }
            for ch in digits {
                self.sendDtmf(String(ch))
            }
        }
        callKit.aecEnabled = aecEnabled
        callKit.onAudioSessionActivated = { [weak self] in
            BackgroundKeepAlive.shared.pauseForCall()
            guard let self, self.callState == .dialing || self.callState == .active else { return }
            self.audioBridge?.handleCallKitAudioSessionActivated(speakerOn: self.speakerOn)
            self.audioBridge?.setMuted(self.muted)
        }
        callKit.onAudioSessionDeactivated = { [weak self] in
            guard let self else { return }
            if self.isBound && self.keepAliveWhileLocked && self.callState == .idle {
                BackgroundKeepAlive.shared.resumeAfterCall()
            }
        }

        BackgroundKeepAlive.shared.setEnabled(isBound && keepAliveWhileLocked)
        registerWidgetControlBridge()
        syncAppBadge()
        syncControlWidgetSnapshot()
    }

    private func registerWidgetControlBridge() {
        SharedControlCommandBridge.shared.registerHandler { [weak self] action, value in
            Task { @MainActor in
                guard let self else { return }
                if self.connectionState == .connected && self.isSocketAlive {
                    self.sendDeviceControl(action: action, value: value, queueIfDisconnected: true)
                } else {
                    SharedWidgetStore.enqueueControlCommand(action: action, value: value)
                    self.applySharedControlStateIfNewer()
                    if self.isBound && !self.isManualUnpair {
                        self.startDiscovery()
                    }
                }
            }
        }
        if controlCommandObserver == nil {
            controlCommandObserver = NotificationCenter.default.addObserver(
                forName: Notification.Name("trrnWidgetControlCommand"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.applySharedControlStateIfNewer()
                    if self.connectionState == .connected && self.isSocketAlive {
                        self.consumePendingWidgetControlCommands()
                    } else if self.isBound && !self.isManualUnpair {
                        self.startDiscovery()
                    }
                }
            }
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                nil,
                { _, _, _, _, _ in
                    NotificationCenter.default.post(name: Notification.Name("trrnWidgetControlCommand"), object: nil)
                },
                SharedControlCommandBridge.darwinNotificationName as CFString,
                nil,
                .deliverImmediately
            )
        }
        if controlStateObserver == nil {
            controlStateObserver = NotificationCenter.default.addObserver(
                forName: Notification.Name("trrnWidgetControlStateUpdated"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.applySharedControlStateIfNewer()
                }
            }
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                nil,
                { _, _, _, _, _ in
                    NotificationCenter.default.post(name: Notification.Name("trrnWidgetControlStateUpdated"), object: nil)
                },
                SharedControlCommandBridge.stateUpdatedNotificationName as CFString,
                nil,
                .deliverImmediately
            )
        }
    }

    func applySharedControlStateIfNewer() {
        let shared = SharedWidgetStore.loadControlState()
        let prevTs = lastControlWidgetSnapshot?.updatedAtMs ?? 0
        guard shared.updatedAtMs > prevTs || (shared.updatedAtMs == prevTs && shared != lastControlWidgetSnapshot) else { return }
        lastControlWidgetSnapshot = shared
        var changed = false
        // Mirror optimistic/intent updates into in-app Control tab without echoing back to SharedWidgetStore (prevents feedback loops)
        if remoteDeviceState.mobileDataEnabled != shared.mobileDataEnabled {
            remoteDeviceState.mobileDataEnabled = shared.mobileDataEnabled
            changed = true
        }
        if remoteDeviceState.dataSimSlot != shared.dataSimSlot {
            remoteDeviceState.dataSimSlot = shared.dataSimSlot
            changed = true
        }
        if remoteDeviceState.hotspotEnabled != shared.hotspotEnabled {
            remoteDeviceState.hotspotEnabled = shared.hotspotEnabled
            changed = true
        }
        if remoteDeviceState.wifiEnabled != shared.wifiEnabled {
            remoteDeviceState.wifiEnabled = shared.wifiEnabled
            changed = true
        }
        if remoteDeviceState.bluetoothEnabled != shared.bluetoothEnabled {
            remoteDeviceState.bluetoothEnabled = shared.bluetoothEnabled
            changed = true
        }
        if remoteDeviceState.airplaneModeEnabled != shared.airplaneModeEnabled {
            remoteDeviceState.airplaneModeEnabled = shared.airplaneModeEnabled
            changed = true
        }
        if remoteDeviceState.flashlightEnabled != shared.flashlightEnabled {
            remoteDeviceState.flashlightEnabled = shared.flashlightEnabled
            changed = true
        }
        if remoteDeviceState.ringerMode != shared.ringerMode {
            remoteDeviceState.ringerMode = shared.ringerMode
            changed = true
        }
        if remoteDeviceState.screenOn != shared.screenOn {
            remoteDeviceState.screenOn = shared.screenOn
            changed = true
        }
        if changed {
            syncDataLiveActivityIfNeeded()
        }
    }

    func handleAppBecameActive() {
        NotificationHelper.shared.clearOngoingCallNotification()
        micPermissionDenied = Self.isMicPermissionDenied()
        applySharedControlStateIfNewer()
        if SharedWidgetStore.consumePendingOpenWifiPicker() {
            requestedTab = 4
            requestedOpenWifiPicker = true
        }
        syncAppBadge()
        syncControlWidgetSnapshot()
        guard isBound else { return }
        if callState == .idle && keepAliveWhileLocked {
            BackgroundKeepAlive.shared.ensureRunningIfEnabled()
        }
        if connectionState == .connected && isSocketAlive {
            sendHeartbeatProbe()
            consumePendingWidgetControlCommands()
            // Only re-sync when stale; live Android observers push changes immediately
            if Date().timeIntervalSince(lastFullSyncAt) > 120 {
                syncAllDataSilently()
            }
        } else if !isManualUnpair {
            if pendingHotspotJoinWhenActive || Self.getLocalWiFiAddress() == nil {
                attemptAutoJoinAndroidHotspot(reason: "app active while disconnected")
            }
            startDiscovery()
        }
    }

    func handleAppEnteredBackground() {
        relockChats()
        if callState == .dialing || callState == .active {
            let label = contactName(for: activeNumber) ?? (activeNumber.isEmpty ? "Active Call" : activeNumber)
            let isOutgoingDialing = (callState == .dialing && callDirection == "out")
            let subtitle = isOutgoingDialing
                ? "Calling… · SIM \(selectedSimSlot + 1)"
                : "Active Call · SIM \(selectedSimSlot + 1)"
            NotificationHelper.shared.notifyOngoingCall(
                title: label,
                subtitle: subtitle,
                isOutgoing: isOutgoingDialing
            )
        } else if isBound && keepAliveWhileLocked {
            var bgTask: UIBackgroundTaskIdentifier = .invalid
            bgTask = UIApplication.shared.beginBackgroundTask(withName: "trrn-bg-handoff") {
                if bgTask != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTask)
                    bgTask = .invalid
                }
            }
            BackgroundKeepAlive.shared.ensureRunningIfEnabled()
            if connectionState == .connected && isSocketAlive {
                sendHeartbeatProbe()
            }
            syncDataLiveActivityIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                if bgTask != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTask)
                    bgTask = .invalid
                }
            }
        }
    }

    var currentBadgeCount: Int {
        switch badgeMode {
        case .combined: return unreadMessagesCount + missedCallsCount
        case .messagesOnly: return unreadMessagesCount
        case .off: return 0
        }
    }

    func syncAppBadge() {
        defaults.set(unreadMessagesCount, forKey: Keys.unreadSmsCount)
        NotificationHelper.shared.updateBadge(count: currentBadgeCount)
        syncWidgetSnapshot()
    }

    func setBadgeMode(_ mode: AppBadgeMode) {
        badgeMode = mode
        defaults.set(mode.rawValue, forKey: Keys.badgeMode)
        syncAppBadge()
    }

    func syncWidgetSnapshot() {
        var latestByKey: [String: SmsMessageEntry] = [:]
        for msg in smsMessages {
            let key = Self.threadMatchKey(msg.address)
            if isThreadKeyLocked(key) { continue }
            if let existing = latestByKey[key] {
                if msg.timestamp >= existing.timestamp {
                    latestByKey[key] = msg
                }
            } else {
                latestByKey[key] = msg
            }
        }
        let topThreads = latestByKey.values
            .sorted { $0.timestamp > $1.timestamp }
            .prefix(3)
            .map { msg -> WidgetSmsPreview in
                let code = msg.direction != "out" ? OtpExtractor.extractCode(from: msg.body, sender: msg.address) : nil
                return WidgetSmsPreview(
                    id: msg.id,
                    sender: contactName(for: msg.address) ?? msg.address,
                    address: msg.address,
                    body: cachedPlainPreview(for: msg),
                    simSlot: msg.simSlot,
                    timestampMs: msg.timestamp,
                    isOutgoing: msg.direction == "out",
                    otpCode: code
                )
            }

        let visibleOtp: DetectedOtp? = latestOtp.flatMap { isThreadLocked(address: $0.sender) ? nil : $0 }
        let snapshot = WidgetMessagesSnapshot(
            unreadSmsCount: unreadMessagesCount,
            missedCallsCount: missedCallsCount,
            isConnected: connectionState == .connected,
            latestOtpCode: visibleOtp?.code,
            latestOtpBrand: visibleOtp?.brand,
            recentPreviews: Array(topThreads),
            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )

        if let prev = lastWidgetSnapshot {
            let same = prev.unreadSmsCount == snapshot.unreadSmsCount &&
                prev.missedCallsCount == snapshot.missedCallsCount &&
                prev.isConnected == snapshot.isConnected &&
                prev.latestOtpCode == snapshot.latestOtpCode &&
                prev.latestOtpBrand == snapshot.latestOtpBrand &&
                prev.recentPreviews == snapshot.recentPreviews
            if same { return }
        }
        lastWidgetSnapshot = snapshot
        SharedWidgetStore.save(snapshot)
    }

    func syncControlWidgetSnapshot(forceReload: Bool = false) {
        let sim1 = simSlots.first(where: { $0.slotIndex == 0 })?.carrier
        let sim2 = simSlots.first(where: { $0.slotIndex == 1 })?.carrier
        let snap = WidgetControlSnapshot(
            isConnected: connectionState == .connected && isSocketAlive,
            peerName: peerDeviceName,
            mobileDataEnabled: remoteDeviceState.mobileDataEnabled,
            dataSimSlot: remoteDeviceState.dataSimSlot,
            hotspotEnabled: remoteDeviceState.hotspotEnabled,
            wifiEnabled: remoteDeviceState.wifiEnabled,
            bluetoothEnabled: remoteDeviceState.bluetoothEnabled,
            airplaneModeEnabled: remoteDeviceState.airplaneModeEnabled,
            flashlightEnabled: remoteDeviceState.flashlightEnabled,
            ringerMode: remoteDeviceState.ringerMode,
            batteryPercent: remoteDeviceState.batteryPercent,
            batteryCharging: remoteDeviceState.batteryCharging,
            screenOn: remoteDeviceState.screenOn,
            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            sim1Carrier: sim1,
            sim2Carrier: sim2,
            wifiSsid: remoteDeviceState.wifiSsid,
            hotspotBand: remoteDeviceState.hotspotBand,
            internetSource: remoteDeviceState.internetSource
        )
        if !forceReload, let prev = lastControlWidgetSnapshot {
            let same = prev.isConnected == snap.isConnected &&
                prev.peerName == snap.peerName &&
                prev.mobileDataEnabled == snap.mobileDataEnabled &&
                prev.dataSimSlot == snap.dataSimSlot &&
                prev.hotspotEnabled == snap.hotspotEnabled &&
                prev.wifiEnabled == snap.wifiEnabled &&
                prev.bluetoothEnabled == snap.bluetoothEnabled &&
                prev.airplaneModeEnabled == snap.airplaneModeEnabled &&
                prev.flashlightEnabled == snap.flashlightEnabled &&
                prev.ringerMode == snap.ringerMode &&
                prev.batteryPercent == snap.batteryPercent &&
                prev.batteryCharging == snap.batteryCharging &&
                prev.screenOn == snap.screenOn &&
                prev.sim1Carrier == snap.sim1Carrier &&
                prev.sim2Carrier == snap.sim2Carrier &&
                prev.wifiSsid == snap.wifiSsid &&
                prev.hotspotBand == snap.hotspotBand &&
                prev.internetSource == snap.internetSource
            if same { return }
        }
        lastControlWidgetSnapshot = snap
        SharedWidgetStore.saveControlState(snap, reloadWidgets: true)
        syncDataLiveActivityIfNeeded()
    }

    func consumePendingWidgetControlCommands() {
        guard connectionState == .connected && isSocketAlive else { return }
        let pending = SharedWidgetStore.consumePendingCommands()
        for cmd in pending {
            sendDeviceControl(action: cmd.action, value: cmd.value)
        }
    }

    func setDataLiveActivity(enabled: Bool) {
        dataLiveActivityEnabled = enabled
        defaults.set(enabled, forKey: Keys.dataLiveActivityEnabled)
        #if canImport(ActivityKit)
        if #available(iOS 16.2, *) {
            if enabled {
                guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                    dataLiveActivityEnabled = false
                    defaults.set(false, forKey: Keys.dataLiveActivityEnabled)
                    remoteDeviceState.lastStatusMessage = "Enable Live Activities in iPhone Settings → Phone."
                    return
                }
                let state = currentLiveActivityState()
                let existing = Activity<AndroidDataAttributes>.activities
                if existing.isEmpty {
                    let attrs = AndroidDataAttributes(deviceName: peerDeviceName)
                    do {
                        _ = try Activity.request(
                            attributes: attrs,
                            content: .init(state: state, staleDate: nil)
                        )
                        remoteDeviceState.lastStatusMessage = "Notification Panel Data Toggle enabled."
                    } catch {
                        dataLiveActivityEnabled = false
                        defaults.set(false, forKey: Keys.dataLiveActivityEnabled)
                        remoteDeviceState.lastStatusMessage = "Could not start Live Activity: \(error.localizedDescription)"
                    }
                } else {
                    Task {
                        let content = ActivityContent(state: state, staleDate: nil)
                        for act in existing {
                            await act.update(content)
                        }
                    }
                }
            } else {
                let existing = Activity<AndroidDataAttributes>.activities
                Task {
                    for act in existing {
                        await act.end(nil, dismissalPolicy: .immediate)
                    }
                }
                remoteDeviceState.lastStatusMessage = "Notification Panel Data Toggle hidden."
            }
        }
        #endif
    }

    private func syncDataLiveActivityIfNeeded() {
        #if canImport(ActivityKit)
        if #available(iOS 16.2, *) {
            let existing = Activity<AndroidDataAttributes>.activities
            guard !existing.isEmpty else { return }
            let state = currentLiveActivityState()
            Task {
                let content = ActivityContent(state: state, staleDate: nil)
                for act in existing {
                    await act.update(content)
                }
            }
        }
        #endif
    }

    #if canImport(ActivityKit)
    @available(iOS 16.2, *)
    private func currentLiveActivityState() -> AndroidDataAttributes.ContentState {
        AndroidDataAttributes.ContentState(
            isConnected: connectionState == .connected && isSocketAlive,
            mobileDataEnabled: remoteDeviceState.mobileDataEnabled,
            dataSimSlot: remoteDeviceState.dataSimSlot,
            batteryPercent: remoteDeviceState.batteryPercent,
            batteryCharging: remoteDeviceState.batteryCharging,
            wifiEnabled: remoteDeviceState.wifiEnabled,
            hotspotEnabled: remoteDeviceState.hotspotEnabled,
            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
    }
    #endif

    func handleIncomingUrl(_ url: URL) {
        guard url.scheme?.lowercased() == "simplecallphone" else { return }
        let host = (url.host ?? "").lowercased()
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let toParam = components?.queryItems?.first(where: { $0.name == "to" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch host {
        case "messages", "sms":
            requestedOtpFilter = false
            requestedTab = 3
            if let toParam, !toParam.isEmpty {
                if isThreadLocked(address: toParam) {
                    pendingLockedThreadAddress = toParam
                    requestedOpenLockedChats = true
                } else {
                    requestedThreadAddress = toParam
                }
            }
        case "compose", "newmessage":
            requestedOtpFilter = false
            requestedTab = 3
            if let toParam, !toParam.isEmpty, isThreadLocked(address: toParam) {
                requestedCompose = false
                pendingLockedThreadAddress = toParam
                requestedOpenLockedChats = true
            } else {
                requestedCompose = true
                if let toParam, !toParam.isEmpty {
                    requestedThreadAddress = toParam
                }
            }
        case "otp":
            requestedOtpFilter = true
            requestedTab = 3
        case "keypad", "dial":
            requestedTab = 2
        case "recents", "calls":
            requestedTab = 0
        case "control":
            requestedTab = 4
            if let section = components?.queryItems?.first(where: { $0.name == "section" })?.value,
               section.lowercased() == "wifi" {
                requestedOpenWifiPicker = true
            }
            if let action = components?.queryItems?.first(where: { $0.name == "action" })?.value,
               let value = components?.queryItems?.first(where: { $0.name == "value" })?.value,
               !action.isEmpty {
                sendDeviceControl(action: action, value: value)
            }
        default:
            requestedTab = 3
        }
    }

    func handleQuickAction(_ actionType: String) {
        switch actionType {
        case "com.trrn.relay.actor.messages":
            requestedOtpFilter = false
            requestedTab = 3
        case "com.trrn.relay.actor.compose":
            requestedOtpFilter = false
            requestedTab = 3
            requestedCompose = true
        case "com.trrn.relay.actor.keypad":
            requestedTab = 2
        default:
            break
        }
    }

    func pauseReplyBubbleAutoDismiss() {
        replyBubbleDismissTask?.cancel()
        replyBubbleDismissTask = nil
    }

    func dismissReplyBubble() {
        replyBubbleDismissTask?.cancel()
        replyBubbleDismissTask = nil
        activeReplyBubble = nil
    }

    func sendQuickReply(bubble: IncomingReplyBubble, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        sendSms(to: bubble.address, body: trimmed, simSlot: bubble.simSlot)
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
        dismissReplyBubble()
    }

    func requestNotificationPermission() {
        NotificationHelper.shared.requestAuthorization()
    }

    func toggleCallKit(_ enabled: Bool) {
        callKitEnabled = enabled
        defaults.set(enabled, forKey: Keys.callKitEnabled)
    }

    func toggleKeepAliveWhileLocked(_ enabled: Bool) {
        keepAliveWhileLocked = enabled
        defaults.set(enabled, forKey: Keys.keepAliveWhileLocked)
        BackgroundKeepAlive.shared.setEnabled(isBound && enabled)
    }

    func toggleAutoCopyOtp(_ enabled: Bool) {
        autoCopyOtp = enabled
        defaults.set(enabled, forKey: Keys.autoCopyOtp)
    }

    func copyOtp(_ code: String) {
        UIPasteboard.general.string = code
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
    }

    func dismissLatestOtp() {
        latestOtp = nil
    }

    func shutdown() {
        pathMonitor?.cancel()
        beaconListener?.stop()
        beaconListener = nil
        discoveryProbeTask?.cancel()
        discoveryProbeTask = nil
        connectWatchdogTask?.cancel()
        connectWatchdogTask = nil
        heartbeatTask?.cancel()
        autoSyncTask?.cancel()
        durationTask?.cancel()
        reconnectTask?.cancel()
        BackgroundKeepAlive.shared.setEnabled(false)
        callKit.reportCallEnded(reason: .remoteEnded)
        NotificationHelper.shared.stopRingtone()
        NotificationHelper.shared.clearIncomingCallNotification()
        closeSocketOnly()
        audioBridge?.stop()
        audioBridge = nil
        if let obs = controlCommandObserver {
            NotificationCenter.default.removeObserver(obs)
            controlCommandObserver = nil
        }
        if let obs = controlStateObserver {
            NotificationCenter.default.removeObserver(obs)
            controlStateObserver = nil
        }
    }

    func selectSimSlot(_ slot: Int) {
        selectedSimSlot = slot
        defaults.set(slot, forKey: Keys.simSlot)
    }

    func toggleAskSimBeforeCall(_ enabled: Bool) {
        askSimBeforeCall = enabled
        defaults.set(enabled, forKey: Keys.askSimBeforeCall)
    }

    func simDisplayName(for sim: SimSlotInfo) -> String {
        let trimmedCarrier = sim.carrier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sim.ready {
            return "\(sim.label) (No SIM)"
        }
        if !trimmedCarrier.isEmpty &&
            trimmedCarrier.caseInsensitiveCompare("No SIM") != .orderedSame &&
            trimmedCarrier.caseInsensitiveCompare(sim.label) != .orderedSame {
            return "\(sim.label) — \(trimmedCarrier)"
        }
        return sim.label
    }

    func callableSimSlots() -> [SimSlotInfo] {
        let ready = simSlots.filter { $0.ready }
        return ready.isEmpty ? simSlots : ready
    }

    func toggleMute() {
        muted.toggle()
        CallHaptics.controlTap()
        audioBridge?.setMuted(muted)
        callKit.requestSetMutedFromApp(muted)
    }

    func toggleSpeaker() {
        speakerOn.toggle()
        CallHaptics.controlTap()
        callKit.updateSpeakerRoute(speakerOn)
        audioBridge?.setSpeaker(speakerOn)
    }

    func toggleAec(_ enabled: Bool) {
        aecEnabled = enabled
        defaults.set(enabled, forKey: Keys.aecEnabled)
        callKit.aecEnabled = enabled
        audioBridge?.setAecEnabled(enabled)
    }

    func toggleMicBoost(_ enabled: Bool) {
        micBoostEnabled = enabled
        defaults.set(enabled, forKey: Keys.micBoostEnabled)
        audioBridge?.setMicBoostEnabled(enabled)
    }

    func setVoiceBoostPercent(_ percent: Int) {
        let clamped = min(max(percent, 100), 200)
        voiceBoostPercent = clamped
        defaults.set(clamped, forKey: Keys.voiceBoostPercent)
        if connectionState == .connected && isSocketAlive {
            sendEnvelope(
                SignalingEnvelope(
                    type: "SET_VOICE_BOOST",
                    deviceId: deviceId,
                    voiceBoostPercent: clamped
                )
            )
        }
    }

    func toggleCallHaptics(_ enabled: Bool) {
        callHapticsEnabled = enabled
        CallHaptics.isEnabled = enabled
        defaults.set(enabled, forKey: Keys.callHapticsEnabled)
        if enabled {
            CallHaptics.controlTap()
        }
    }

    func toggleVibrateForIncomingCall(_ enabled: Bool) {
        vibrateForIncomingCall = enabled
        defaults.set(enabled, forKey: Keys.vibrateForIncomingCall)
        if enabled {
            NotificationHelper.shared.previewVibratePattern(incomingVibratePattern)
        }
    }

    func setIncomingVibratePattern(_ pattern: IncomingVibratePattern) {
        incomingVibratePattern = pattern
        defaults.set(pattern.rawValue, forKey: Keys.incomingVibratePattern)
        if vibrateForIncomingCall {
            NotificationHelper.shared.previewVibratePattern(pattern)
        }
    }

    func previewIncomingVibrate() {
        NotificationHelper.shared.previewVibratePattern(incomingVibratePattern)
    }

    func setRingtonePreset(_ preset: RingtonePreset) {
        if preset == .custom && !NotificationHelper.shared.customRingtoneExists(fileName: customRingtoneFileName) {
            soundStatusMessage = "Import an audio file first to use a custom ringtone."
            return
        }
        if isPreviewingRingtone {
            NotificationHelper.shared.stopPreview()
            isPreviewingRingtone = false
        }
        ringtonePreset = preset
        defaults.set(preset.rawValue, forKey: Keys.ringtonePreset)
        applyRingtoneToCallKit()
        soundStatusMessage = "Ringtone set to \(preset.label)."
    }

    func applyRingtoneToCallKit() {
        let soundName = NotificationHelper.shared.soundFileNameForCallKit(
            preset: ringtonePreset,
            customFileName: customRingtoneFileName
        )
        callKit.updateRingtoneSound(soundName)
    }

    func togglePreviewRingtone() {
        if isPreviewingRingtone {
            NotificationHelper.shared.stopPreview()
            isPreviewingRingtone = false
            return
        }
        isPreviewingRingtone = true
        NotificationHelper.shared.previewRingtone(
            preset: ringtonePreset,
            customFileName: customRingtoneFileName
        ) { [weak self] in
            Task { @MainActor in
                self?.isPreviewingRingtone = false
            }
        }
    }

    func importCustomRingtone(from url: URL) {
        soundStatusMessage = "Importing audio file..."
        let displayName = url.deletingPathExtension().lastPathComponent
        NotificationHelper.shared.importCustomRingtone(from: url) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .success(let savedFileName):
                    self.customRingtoneFileName = savedFileName
                    self.customRingtoneDisplayName = displayName.isEmpty ? "Custom Audio" : displayName
                    self.ringtonePreset = .custom
                    self.defaults.set(savedFileName, forKey: Keys.customRingtoneFileName)
                    self.defaults.set(self.customRingtoneDisplayName, forKey: Keys.customRingtoneDisplayName)
                    self.defaults.set(RingtonePreset.custom.rawValue, forKey: Keys.ringtonePreset)
                    self.applyRingtoneToCallKit()
                    self.soundStatusMessage = "Imported \"\(self.customRingtoneDisplayName ?? "Custom Audio")\" (trimmed to max 28s for iOS calls)."
                case .failure(let error):
                    self.soundStatusMessage = "Import failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func removeCustomRingtone() {
        NotificationHelper.shared.stopPreview()
        isPreviewingRingtone = false
        NotificationHelper.shared.removeCustomRingtone()
        customRingtoneFileName = nil
        customRingtoneDisplayName = nil
        defaults.removeObject(forKey: Keys.customRingtoneFileName)
        defaults.removeObject(forKey: Keys.customRingtoneDisplayName)
        if ringtonePreset == .custom {
            ringtonePreset = .systemDefault
            defaults.set(RingtonePreset.systemDefault.rawValue, forKey: Keys.ringtonePreset)
        }
        applyRingtoneToCallKit()
        soundStatusMessage = "Custom ringtone removed. Using \(ringtonePreset.label)."
    }

    func setSmsTonePreset(_ preset: SmsTonePreset) {
        smsTonePreset = preset
        defaults.set(preset.rawValue, forKey: Keys.smsTonePreset)
        NotificationHelper.shared.previewSmsTone(preset: preset)
    }

    func toggleVibrateForIncomingSms(_ enabled: Bool) {
        vibrateForIncomingSms = enabled
        defaults.set(enabled, forKey: Keys.vibrateForIncomingSms)
        if enabled {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    func playDtmfFeedback(_ digit: String) {
        CallHaptics.controlTap()
        let toneMap: [String: SystemSoundID] = [
            "0": 1200, "1": 1201, "2": 1202, "3": 1203,
            "4": 1204, "5": 1205, "6": 1206, "7": 1207,
            "8": 1208, "9": 1209, "*": 1210, "#": 1211
        ]
        if let sid = toneMap[digit] {
            AudioServicesPlaySystemSound(sid)
        }
    }

    func sendDtmf(_ digit: String) {
        playDtmfFeedback(digit)
        guard callState == .active || callState == .dialing else { return }
        sendEnvelope(SignalingEnvelope(type: "DTMF", deviceId: deviceId, dtmfDigit: digit))
    }

    func setHold(_ hold: Bool) {
        isOnHold = hold
        CallHaptics.controlTap()
        sendEnvelope(SignalingEnvelope(type: "HOLD", deviceId: deviceId, isOnHold: hold))
    }

    func toggleHold() {
        setHold(!isOnHold)
    }

    func swapCalls() {
        CallHaptics.controlTap()
        isOnHold = false
        waitingNumber = nil
        waitingRequestId = nil
        sendEnvelope(SignalingEnvelope(type: "SWAP_CALLS", deviceId: deviceId))
    }

    func rejectWaitingCall() {
        CallHaptics.controlTap()
        waitingNumber = nil
        waitingRequestId = nil
        sendEnvelope(SignalingEnvelope(type: "REJECT_WAITING", deviceId: deviceId))
    }

    func toggleRecording() {
        CallHaptics.controlTap()
        if isRecording {
            sendEnvelope(SignalingEnvelope(type: "RECORD_STOP", deviceId: deviceId))
            isRecording = false
        } else {
            sendEnvelope(SignalingEnvelope(type: "RECORD_START", deviceId: deviceId))
            isRecording = true
        }
    }

    func refreshRecordings() {
        sendEnvelope(SignalingEnvelope(type: "RECORDINGS_LIST", deviceId: deviceId))
    }

    nonisolated private static func recordingsDirectory() -> URL? {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = docs.appendingPathComponent("Recordings", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    nonisolated private static func safeRecordingFilename(_ id: String) -> String {
        let filtered = id.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        let base = filtered.isEmpty ? "recording" : filtered
        return "\(base).wav"
    }

    nonisolated private static func friendlyRecordingFilename(
        label: String,
        number: String,
        date: Date = Date(),
        fallbackId: String
    ) -> String {
        let sanitize: (String) -> String = { raw in
            let cleaned = raw
                .replacingOccurrences(of: " ", with: "_")
                .filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "+" }
            return cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "_-"))
        }
        let safeLabel = sanitize(label)
        let safeNum = sanitize(number)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let stamp = fmt.string(from: date)
        if !safeLabel.isEmpty && !safeNum.isEmpty && safeLabel.lowercased() != safeNum.lowercased() {
            return "\(safeLabel)_\(safeNum)_\(stamp).wav"
        } else if !safeNum.isEmpty {
            return "\(safeNum)_\(stamp).wav"
        } else if !safeLabel.isEmpty {
            return "\(safeLabel)_\(stamp).wav"
        }
        return safeRecordingFilename(fallbackId)
    }

    func refreshLocalRecordings() {
        Task.detached(priority: .utility) { [weak self] in
            guard let dir = Self.recordingsDirectory() else { return }
            let fm = FileManager.default
            let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .creationDateKey]
            guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
                await MainActor.run { self?.localRecordings = [] }
                return
            }
            let items: [LocalCallRecording] = urls
                .filter { $0.pathExtension.lowercased() == "wav" || $0.pathExtension.lowercased() == "m4a" }
                .compactMap { url in
                    let vals = try? url.resourceValues(forKeys: Set(keys))
                    let size = Int64(vals?.fileSize ?? 0)
                    let mod = vals?.contentModificationDate ?? vals?.creationDate ?? Date.distantPast
                    return LocalCallRecording(url: url, fileName: url.lastPathComponent, sizeBytes: size, modifiedAt: mod)
                }
                .sorted { $0.modifiedAt > $1.modifiedAt }
            await MainActor.run {
                self?.localRecordings = items
            }
        }
    }

    func playLocalRecording(url: URL) {
        if playingRecordingURL == url {
            stopLocalRecordingPlayback()
            return
        }
        stopLocalRecordingPlayback()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.duckOthers])
        try? session.setActive(true)
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.prepareToPlay()
            player.play()
            recordingPlayer = player
            playingRecordingURL = url
            let duration = max(0.2, player.duration)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64((duration + 0.2) * 1_000_000_000))
                await MainActor.run {
                    if self?.playingRecordingURL == url && self?.recordingPlayer?.isPlaying != true {
                        self?.stopLocalRecordingPlayback()
                    }
                }
            }
        } catch {
            recordingStatusMessage = "Could not play recording."
        }
    }

    func stopLocalRecordingPlayback() {
        recordingPlayer?.stop()
        recordingPlayer = nil
        playingRecordingURL = nil
        if callState == .idle && keepAliveWhileLocked {
            BackgroundKeepAlive.shared.ensureRunningIfEnabled()
        }
    }

    func deleteLocalRecording(url: URL) {
        if playingRecordingURL == url {
            stopLocalRecordingPlayback()
        }
        try? FileManager.default.removeItem(at: url)
        localRecordings.removeAll { $0.url == url }
        downloadedRecordingURLs = downloadedRecordingURLs.filter { $0.value != url }
    }

    private func enqueueAutoDownloadRecording(_ id: String) {
        guard !id.isEmpty else { return }
        guard localRecordingURL(for: id) == nil else { return }
        if downloadingRecordingId == id || autoDownloadRecordingQueue.contains(id) { return }
        if downloadingRecordingId == nil {
            downloadRecording(id, silent: true)
        } else {
            autoDownloadRecordingQueue.append(id)
        }
    }

    private func drainAutoDownloadRecordingQueue() {
        guard downloadingRecordingId == nil, !autoDownloadRecordingQueue.isEmpty else { return }
        let nextId = autoDownloadRecordingQueue.removeFirst()
        downloadRecording(nextId, silent: true)
    }

    func localRecordingURL(for id: String) -> URL? {
        if let cached = downloadedRecordingURLs[id],
           FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        guard let url = Self.recordingsDirectory()?.appendingPathComponent(Self.safeRecordingFilename(id)),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return url
    }

    func downloadRecording(_ id: String, silent: Bool = false) {
        guard connectionState == .connected else {
            if !silent {
                recordingStatusMessage = "Connect to your Android phone first to download recordings."
            }
            return
        }
        if let existing = localRecordingURL(for: id) {
            downloadedRecordingURLs[id] = existing
            if !silent {
                recordingStatusMessage = "Recording is ready to play or share."
            }
            return
        }
        guard downloadingRecordingId == nil else {
            if !autoDownloadRecordingQueue.contains(id) {
                autoDownloadRecordingQueue.append(id)
            }
            return
        }
        downloadingRecordingId = id
        if !silent {
            recordingStatusMessage = "Downloading recording..."
        }
        sendEnvelope(SignalingEnvelope(type: "RECORDING_GET", deviceId: deviceId, recordingId: id))
    }

    func deleteRecording(_ id: String) {
        recordings.removeAll { $0.id == id }
        if let local = downloadedRecordingURLs.removeValue(forKey: id) {
            deleteLocalRecording(url: local)
        } else if let url = Self.recordingsDirectory()?.appendingPathComponent(Self.safeRecordingFilename(id)) {
            deleteLocalRecording(url: url)
        }
        sendEnvelope(SignalingEnvelope(type: "RECORDING_DELETE", deviceId: deviceId, recordingId: id))
    }

    func persistLastReadByThread() {
        var box: [String: NSNumber] = [:]
        for (k, v) in lastReadTimestampByThread {
            box[k] = NSNumber(value: v)
        }
        defaults.set(box, forKey: Keys.lastReadByThread)
    }

    func persistManuallyUnreadThreads() {
        defaults.set(Array(manuallyUnreadThreadKeys), forKey: Keys.manuallyUnreadThreads)
    }

    private func persistPinnedMessages() {
        defaults.set(pinnedMessageIdsByThread, forKey: Keys.pinnedMessagesByThread)
    }

    func threadUnreadCount(address: String) -> Int {
        let key = Self.threadMatchKey(address)
        guard !key.isEmpty else { return 0 }
        let lastRead = lastReadTimestampByThread[key] ?? 0
        var count = 0
        for msg in smsMessages where msg.direction != "out" {
            if Self.threadMatchKey(msg.address) == key && msg.timestamp > lastRead {
                count += 1
            }
        }
        if count == 0 && manuallyUnreadThreadKeys.contains(key) {
            return 1
        }
        return count
    }

    func isThreadUnread(address: String) -> Bool {
        let key = Self.threadMatchKey(address)
        guard !key.isEmpty else { return false }
        if manuallyUnreadThreadKeys.contains(key) { return true }
        let lastRead = lastReadTimestampByThread[key] ?? 0
        return smsMessages.contains { msg in
            msg.direction != "out" && Self.threadMatchKey(msg.address) == key && msg.timestamp > lastRead
        }
    }

    func recomputeUnreadMessagesCount(syncBadge: Bool = true) {
        var unreadByKey: [String: Int] = [:]
        for msg in smsMessages where msg.direction != "out" {
            let key = Self.threadMatchKey(msg.address)
            guard !key.isEmpty, !isThreadKeyLocked(key) else { continue }
            let lastRead = lastReadTimestampByThread[key] ?? 0
            if msg.timestamp > lastRead {
                unreadByKey[key, default: 0] += 1
            }
        }
        for key in manuallyUnreadThreadKeys where !isThreadKeyLocked(key) {
            if unreadByKey[key] == nil {
                unreadByKey[key] = 1
            }
        }
        unreadMessagesCount = unreadByKey.values.reduce(0, +)
        if syncBadge {
            syncAppBadge()
        }
    }

    var unreadLockedMessagesCount: Int {
        var unreadByKey: [String: Int] = [:]
        for msg in smsMessages where msg.direction != "out" {
            let key = Self.threadMatchKey(msg.address)
            guard !key.isEmpty, isThreadKeyLocked(key) else { continue }
            let lastRead = lastReadTimestampByThread[key] ?? 0
            if msg.timestamp > lastRead {
                unreadByKey[key, default: 0] += 1
            }
        }
        for key in manuallyUnreadThreadKeys where isThreadKeyLocked(key) {
            if unreadByKey[key] == nil {
                unreadByKey[key] = 1
            }
        }
        return unreadByKey.values.reduce(0, +)
    }

    func setAppThemeMode(_ mode: AppThemeMode) {
        appThemeMode = mode
        defaults.set(mode.rawValue, forKey: Keys.appThemeMode)
    }

    func setAppAccentTheme(_ accent: AppAccentTheme) {
        appAccentTheme = accent
        defaults.set(accent.rawValue, forKey: Keys.appAccentTheme)
    }

    func markThreadRead(address: String) {
        let key = Self.threadMatchKey(address)
        if !key.isEmpty {
            // Only advance the read cursor to an actual synced incoming message timestamp —
            // never to iPhone's local wall-clock `now`, which could hide future Android SMS if clocks skew.
            if let latestIncomingTs = smsMessages
                .filter({ $0.direction != "out" && Self.threadMatchKey($0.address) == key })
                .map(\.timestamp)
                .max() {
                let prev = lastReadTimestampByThread[key] ?? 0
                if latestIncomingTs > prev {
                    lastReadTimestampByThread[key] = latestIncomingTs
                    persistLastReadByThread()
                }
            }
            if manuallyUnreadThreadKeys.remove(key) != nil {
                persistManuallyUnreadThreads()
            }
            recomputeUnreadMessagesCount()
        }
        sendEnvelope(SignalingEnvelope(type: "SMS_MARK_READ", deviceId: deviceId, to: address))
    }

    func markThreadUnread(address: String) {
        let key = Self.threadMatchKey(address)
        guard !key.isEmpty else { return }
        CallHaptics.controlTap()
        manuallyUnreadThreadKeys.insert(key)
        persistManuallyUnreadThreads()
        recomputeUnreadMessagesCount()
    }

    func pinnedMessageId(for address: String) -> String? {
        let key = Self.threadMatchKey(address)
        guard !key.isEmpty else { return nil }
        return pinnedMessageIdsByThread[key]
    }

    func togglePinMessage(id: String, address: String) {
        let key = Self.threadMatchKey(address)
        guard !key.isEmpty else { return }
        CallHaptics.controlTap()
        if pinnedMessageIdsByThread[key] == id {
            pinnedMessageIdsByThread.removeValue(forKey: key)
        } else {
            pinnedMessageIdsByThread[key] = id
        }
        persistPinnedMessages()
    }

    func deleteSms(_ entry: SmsMessageEntry) {
        smsMutationEpoch &+= 1
        smsMessages.removeAll { $0.id == entry.id }
        let key = Self.threadMatchKey(entry.address)
        if !key.isEmpty && pinnedMessageIdsByThread[key] == entry.id {
            pinnedMessageIdsByThread.removeValue(forKey: key)
            persistPinnedMessages()
        }
        persistSms()
        rebuildSmsCachesInBackground()
        recomputeUnreadMessagesCount()
        sendEnvelope(SignalingEnvelope(type: "SMS_DELETE", deviceId: deviceId, messageId: entry.id))
    }

    func isBlocked(_ raw: String) -> Bool {
        let key = Self.threadMatchKey(raw)
        if key.isEmpty { return false }
        return blockedNumbers.contains { Self.threadMatchKey($0) == key }
    }

    func blockNumber(_ raw: String) {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !isBlocked(clean) {
            blockedNumbers.insert(clean, at: 0)
            defaults.set(blockedNumbers, forKey: Keys.blockedNumbers)
        }
        sendEnvelope(SignalingEnvelope(type: "BLOCK_NUMBER", deviceId: deviceId, blockedNumber: clean))
    }

    func unblockNumber(_ raw: String) {
        let key = Self.threadMatchKey(raw)
        blockedNumbers.removeAll { Self.threadMatchKey($0) == key }
        defaults.set(blockedNumbers, forKey: Keys.blockedNumbers)
        sendEnvelope(SignalingEnvelope(type: "UNBLOCK_NUMBER", deviceId: deviceId, blockedNumber: raw))
    }

    func isThreadPinned(address: String) -> Bool {
        let key = Self.threadMatchKey(address)
        guard !key.isEmpty else { return false }
        return pinnedThreadKeys.contains(key)
    }

    func togglePinThread(address: String) {
        let key = Self.threadMatchKey(address)
        guard !key.isEmpty else { return }
        CallHaptics.controlTap()
        if let idx = pinnedThreadKeys.firstIndex(of: key) {
            pinnedThreadKeys.remove(at: idx)
        } else {
            pinnedThreadKeys.insert(key, at: 0)
        }
        defaults.set(pinnedThreadKeys, forKey: Keys.pinnedThreads)
    }

    func isThreadKeyLocked(_ key: String) -> Bool {
        guard !key.isEmpty else { return false }
        return lockedThreadKeys.contains(key)
    }

    func isThreadLocked(address: String) -> Bool {
        isThreadKeyLocked(Self.threadMatchKey(address))
    }

    @discardableResult
    func toggleLockThread(address: String) -> Bool {
        let key = Self.threadMatchKey(address)
        guard !key.isEmpty else { return false }
        CallHaptics.controlTap()
        let nowLocked: Bool
        if let idx = lockedThreadKeys.firstIndex(of: key) {
            lockedThreadKeys.remove(at: idx)
            nowLocked = false
        } else {
            lockedThreadKeys.insert(key, at: 0)
            nowLocked = true
            if let otp = latestOtp, Self.threadMatchKey(otp.sender) == key {
                latestOtp = nil
            }
            if activeThreadKey == key {
                activeThreadKey = nil
            }
            NotificationHelper.shared.clearNotifications(forThreadKey: key)
        }
        defaults.set(lockedThreadKeys, forKey: Keys.lockedThreads)
        recomputeUnreadMessagesCount()
        return nowLocked
    }

    func relockChats() {
        if isLockedChatsUnlocked {
            isLockedChatsUnlocked = false
        }
    }

    func authenticateForLockedChats(
        reason: String = "Unlock your Locked Chats",
        completion: @escaping (Bool, String?) -> Void
    ) {
        let context = LAContext()
        context.localizedFallbackTitle = "Use Passcode"
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            completion(
                false,
                "Set up Face ID, Touch ID, or an iPhone passcode in Settings to open Locked Chats."
            )
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, evalError in
            DispatchQueue.main.async {
                if success {
                    completion(true, nil)
                    return
                }
                if let laErr = evalError as? LAError {
                    switch laErr.code {
                    case .userCancel, .systemCancel, .appCancel:
                        completion(false, nil)
                    case .passcodeNotSet, .biometryNotEnrolled, .biometryNotAvailable:
                        completion(false, "Set up Face ID, Touch ID, or an iPhone passcode in Settings to open Locked Chats.")
                    case .biometryLockout:
                        completion(false, "Face ID is locked. Use your iPhone passcode to unlock Locked Chats.")
                    default:
                        completion(false, "Authentication failed. Locked Chats remain hidden.")
                    }
                } else {
                    completion(false, "Authentication failed. Locked Chats remain hidden.")
                }
            }
        }
    }

    func rememberKnownAddresses(_ incoming: [String]) {
        let combined = incoming + knownHostAddresses
        var seen = Set<String>()
        var cleaned: [String] = []
        for raw in combined {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  Self.isAllowedHotspotHost(trimmed) else { continue }
            if seen.insert(trimmed).inserted {
                cleaned.append(trimmed)
            }
        }
        cleaned.sort { a, b in
            func rank(_ s: String) -> Int {
                if s.hasPrefix("192.168.") { return 0 }
                if s.hasPrefix("172.20.10.") { return 1 }
                if s.hasPrefix("10.") { return 2 }
                return 3
            }
            return rank(a) < rank(b)
        }
        let capped = Array(cleaned.prefix(12))
        if capped != knownHostAddresses {
            knownHostAddresses = capped
            defaults.set(capped, forKey: Keys.knownAddresses)
            persistPeerConfigToKeychain()
        }
    }

    func persistPeerConfigToKeychain() {
        guard isBound, let token = PeerConfigKeychain.loadBoundToken(), !token.isEmpty else { return }
        let json = exportPeerConfigJson()
        if !json.isEmpty {
            PeerConfigKeychain.savePeerConfig(json)
        }
        PeerConfigKeychain.saveDeviceId(deviceId)
    }

    func exportPeerConfigJson() -> String {
        let cfg = SavedPeerConfig(
            deviceId: peerDeviceId,
            deviceName: peerDeviceName,
            authToken: PeerConfigKeychain.loadBoundToken() ?? "",
            knownAddresses: knownHostAddresses
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(cfg), let str = String(data: data, encoding: .utf8) {
            return str
        }
        return ""
    }

    @discardableResult
    func importPeerConfigFile(url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            configStatusMessage = "Could not read backup file."
            errorBanner = "Could not read the selected backup file."
            return false
        }
        return importPeerConfigJson(text)
    }

    @discardableResult
    func importPeerConfigJson(_ raw: String) -> Bool {
        guard let data = raw.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let cfg = try? JSONDecoder().decode(SavedPeerConfig.self, from: data),
              !cfg.authToken.isEmpty else {
            configStatusMessage = "Invalid backup config file."
            errorBanner = "Selected backup file is not a valid Phone connection backup."
            return false
        }
        PeerConfigKeychain.saveBoundToken(cfg.authToken)
        defaults.removeObject(forKey: Keys.boundToken)
        defaults.set(true, forKey: Keys.isBound)
        defaults.set(cfg.deviceId, forKey: Keys.peerDeviceId)
        defaults.set(cfg.deviceName, forKey: Keys.peerDeviceName)
        self.isBound = true
        self.isManualUnpair = false
        self.errorBanner = nil
        self.peerDeviceId = cfg.deviceId
        self.peerDeviceName = cfg.deviceName.isEmpty ? "Actual Phone" : cfg.deviceName
        self.rememberKnownAddresses(cfg.knownAddresses)
        if let firstIp = knownHostAddresses.first {
            self.discoveredHostIp = firstIp
            self.manualHostIp = firstIp
            defaults.set(firstIp, forKey: Keys.boundHostIp)
        }
        persistPeerConfigToKeychain()
        configStatusMessage = "Restored \(self.peerDeviceName) (\(knownHostAddresses.count) saved addresses)."
        startDiscovery()
        return true
    }

    // MARK: - Contacts & Caller ID Lookup

    func contactName(for rawPhone: String) -> String? {
        let needle = Self.phoneMatchKey(rawPhone)
        guard !needle.isEmpty else { return nil }
        return contacts.first { Self.phoneMatchKey($0.phone) == needle }?.name
    }

    func addContact(name: String, phone: String) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPhone = EmergencyGuard.sanitize(phone)
        guard !cleanName.isEmpty, !cleanPhone.isEmpty else { return }
        let entry = ContactEntry(id: UUID().uuidString, name: cleanName, phone: cleanPhone)
        mergeContacts([entry])
        contactStatusMessage = "Saved \(cleanName)."
    }

    func importFromiPhoneContacts() {
        let store = CNContactStore()
        store.requestAccess(for: .contacts) { [weak self] granted, error in
            Task { @MainActor in
                guard let self else { return }
                if !granted || error != nil {
                    self.contactStatusMessage = "Allow Contacts access in iPhone Settings to import."
                    return
                }
                let keys: [CNKeyDescriptor] = [
                    CNContactGivenNameKey as CNKeyDescriptor,
                    CNContactFamilyNameKey as CNKeyDescriptor,
                    CNContactOrganizationNameKey as CNKeyDescriptor,
                    CNContactPhoneNumbersKey as CNKeyDescriptor
                ]
                var imported: [ContactEntry] = []
                let request = CNContactFetchRequest(keysToFetch: keys)
                do {
                    try store.enumerateContacts(with: request) { cn, _ in
                        let fullName = "\(cn.givenName) \(cn.familyName)".trimmingCharacters(in: .whitespaces)
                        let displayName = fullName.isEmpty ? cn.organizationName.trimmingCharacters(in: .whitespaces) : fullName
                        for number in cn.phoneNumbers {
                            let phone = EmergencyGuard.sanitize(number.value.stringValue)
                            if !phone.isEmpty {
                                imported.append(
                                    ContactEntry(
                                        id: "\(cn.identifier)-\(phone)",
                                        name: displayName.isEmpty ? phone : displayName,
                                        phone: phone
                                    )
                                )
                            }
                        }
                    }
                    self.mergeContacts(imported)
                    self.contactStatusMessage = "Imported \(imported.count) numbers from iPhone."
                } catch {
                    self.contactStatusMessage = "Could not read iPhone contacts."
                }
            }
        }
    }

    func importFromActualPhone() {
        guard connectionState == .connected else {
            contactStatusMessage = "Connect to your Actual phone first to update contacts."
            return
        }
        guard callState == .idle else {
            contactStatusMessage = "Finish your current call before updating contacts."
            return
        }
        pendingManualContactUpdate = true
        contactStatusMessage = "Checking Actual phone for new contacts..."
        sendEnvelope(SignalingEnvelope(type: "SYNC_CONTACTS", deviceId: deviceId))
    }

    @discardableResult
    private func mergeContacts(_ incoming: [ContactEntry], onlyAddNew: Bool = false) -> Int {
        var byKey: [String: ContactEntry] = [:]
        for existing in contacts {
            let key = Self.phoneMatchKey(existing.phone)
            if !key.isEmpty { byKey[key] = existing }
        }
        var addedCount = 0
        for item in incoming {
            let key = Self.phoneMatchKey(item.phone)
            guard !key.isEmpty else { continue }
            if byKey[key] == nil {
                byKey[key] = item
                addedCount += 1
            } else if !onlyAddNew {
                byKey[key] = item
            }
        }
        let sorted = byKey.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        contacts = sorted
        contactsPersistTask?.cancel()
        let snapshot = sorted
        contactsPersistTask = Task.detached(priority: .utility) {
            if let encoded = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(encoded, forKey: Keys.contacts)
            }
        }
        return addedCount
    }

    // MARK: - Synced SMS Messages (Full History, Sent & Received, Retry)

    private func sendDeltaSmsRequest() {
        let since = lastSyncedSmsTimestamp > 0 ? max(0, lastSyncedSmsTimestamp - 5_000) : 0
        sendEnvelope(
            SignalingEnvelope(
                type: "SYNC_SMS",
                deviceId: deviceId,
                sinceTimestamp: since > 0 ? since : nil,
                isDelta: since > 0 ? true : nil
            )
        )
    }

    private func sendDeltaCallLogRequest() {
        let since = lastSyncedCallLogTimestamp > 0 ? max(0, lastSyncedCallLogTimestamp - 5_000) : 0
        sendEnvelope(
            SignalingEnvelope(
                type: "SYNC_CALL_LOG",
                deviceId: deviceId,
                sinceTimestamp: since > 0 ? since : nil,
                isDelta: since > 0 ? true : nil
            )
        )
    }

    func updateSmsSyncCursor(_ timestamp: Int64) {
        if timestamp > lastSyncedSmsTimestamp {
            lastSyncedSmsTimestamp = timestamp
            defaults.set(NSNumber(value: timestamp), forKey: Keys.lastSyncedSmsTs)
        }
    }

    private func updateCallLogSyncCursor(_ timestamp: Int64) {
        if timestamp > lastSyncedCallLogTimestamp {
            lastSyncedCallLogTimestamp = timestamp
            defaults.set(NSNumber(value: timestamp), forKey: Keys.lastSyncedCallLogTs)
        }
    }

    private func flushPendingPostCallSyncIfNeeded() {
        guard pendingPostCallSync else { return }
        pendingPostCallSync = false
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self,
                      self.connectionState == .connected,
                      self.isSocketAlive,
                      self.callState == .idle else { return }
                self.sendDeltaSmsRequest()
                self.sendDeltaCallLogRequest()
            }
        }
    }

    func syncAllDataSilently() {
        guard connectionState == .connected && isSocketAlive else { return }
        if callState != .idle {
            pendingPostCallSync = true
            return
        }
        lastFullSyncAt = Date()
        if !hasSyncedContactsOnce {
            sendEnvelope(SignalingEnvelope(type: "SYNC_CONTACTS", deviceId: deviceId))
        }
        sendDeltaSmsRequest()
        sendDeltaCallLogRequest()
    }

    func syncMessages() {
        guard connectionState == .connected else { return }
        if callState != .idle {
            pendingPostCallSync = true
            return
        }
        sendDeltaSmsRequest()
    }

    func syncCallLog() {
        guard connectionState == .connected else { return }
        if callState != .idle {
            pendingPostCallSync = true
            return
        }
        sendDeltaCallLogRequest()
    }

    func requestDeviceState() {
        guard connectionState == .connected else { return }
        sendEnvelope(
            SignalingEnvelope(
                type: "REQUEST_DEVICE_STATE",
                deviceId: deviceId,
                requestId: UUID().uuidString
            )
        )
    }

    // MARK: - Network Change Auto-Reconnect & Discovery

    private func startNetworkPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let wifiIp = Self.getLocalWiFiAddress() ?? ""
            let signature = "\(path.status)-\(wifiIp)"
            Task { @MainActor in
                let prevWifiIp = self.lastWifiIp
                let changed = !self.lastPathSignature.isEmpty && signature != self.lastPathSignature
                self.lastPathSignature = signature
                self.lastWifiIp = wifiIp

                guard !self.isManualUnpair else { return }

                // If Wi-Fi disconnected completely, automatically join the paired Android hotspot!
                if self.isBound && wifiIp.isEmpty && !(self.connectionState == .connected && self.isSocketAlive) {
                    self.attemptAutoJoinAndroidHotspot(reason: "wifi disconnected")
                }

                guard path.status == .satisfied, changed else { return }

                // Never knock a healthy live socket into .reconnecting on background cellular/AWDL/utun churn!
                if self.isSocketAlive && self.webSocketTask?.state == .running {
                    if self.connectionState != .connected && self.isBound && self.activeSessionToken != nil {
                        self.connectionState = .connected
                        self.statusDetail = "Ready"
                        self.errorBanner = nil
                    }
                    // If Wi-Fi IP actually changed, probe the existing socket softly instead of tearing it down
                    if !wifiIp.isEmpty && wifiIp != prevWifiIp {
                        self.sendHeartbeatProbe()
                    }
                    return
                }

                if self.isBound {
                    self.startDiscovery()
                } else if self.connectionState == .disconnected {
                    self.startDiscovery()
                }
            }
        }
        self.pathMonitor = monitor
        monitor.start(queue: DispatchQueue.global(qos: .utility))
    }

    func startDiscovery() {
        // Never disrupt a healthy live connection — self-heal UI state if anything bumped it
        if isSocketAlive && webSocketTask?.state == .running {
            if isBound && activeSessionToken != nil && connectionState != .connected {
                connectionState = .connected
                statusDetail = "Ready"
                errorBanner = nil
            }
            return
        }
        // Let an in-flight connect attempt finish its 9s watchdog instead of resetting it
        if connectionState == .connecting && Date().timeIntervalSince(connectStartedAt) < 9.0 {
            return
        }
        isManualUnpair = false
        errorBanner = nil
        reconnectTask?.cancel()
        if isBound {
            connectionState = .reconnecting
            statusDetail = "Finding Actual phone on Hotspot..."
        } else {
            connectionState = .searching
            statusDetail = "Looking for your Actual phone on its Hotspot..."
        }
        if let saved = defaults.string(forKey: Keys.boundHostIp), Self.isAllowedHotspotHost(saved) {
            discoveredHostIp = saved
        } else {
            discoveredHostIp = nil
        }

        // 1. Try saved Hotspot gateway IP directly in parallel right away
        if isBound,
           let savedIp = discoveredHostIp,
           Self.isAllowedHotspotHost(savedIp),
           let token = PeerConfigKeychain.loadBoundToken(),
           !token.isEmpty {
            let failedRecently = failedHostCooldown[savedIp].map { Date().timeIntervalSince($0) < 1.0 } ?? false
            if !failedRecently {
                connectWebSocket(address: savedIp, pin: nil, token: token)
            }
        }
        // If not yet associated on Hotspot, nudge auto-join immediately in parallel
        if isBound && Self.getLocalWiFiAddress() == nil && !isManualUnpair {
            attemptAutoJoinAndroidHotspot(reason: "discovery without hotspot ip")
        }

        // 2. Listen continuously for directed UDP presence beacons from the Android Hotspot interface
        let requiredId = (isBound && !peerDeviceId.isEmpty) ? peerDeviceId : nil
        if let existing = beaconListener, existing.isRunning {
            existing.updateExpectedDeviceId(requiredId)
        } else {
            let listener = UdpBeaconListener(
                port: ActorConstants.udpDiscoveryPort,
                expectedDeviceId: requiredId
            ) { [weak self] foundIp in
                Task { @MainActor in
                    guard let self, !(self.connectionState == .connected && self.isSocketAlive) else { return }
                    self.handleHostFound(foundIp, bypassCooldown: true)
                }
            }
            beaconListener = listener
            listener.start()
        }

        // 3. Probe only direct Hotspot gateway candidates (no Bonjour/mDNS and no /24 LAN scanning)
        discoveryProbeTask?.cancel()
        discoveryProbeTask = Task { [weak self] in
            guard let self else { return }
            await self.probeCommonHostAddresses()
        }
    }

    nonisolated static func isAllowedHotspotHost(_ rawIp: String) -> Bool {
        let ip = rawIp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ip.isEmpty,
              !ip.hasPrefix("ws://"),
              !ip.hasPrefix("wss://") else { return false }
        return UdpBeaconListener.isHotspotGatewayIpv4(ip)
    }

    private func probeCommonHostAddresses() async {
        var candidates: [String] = []
        if let saved = defaults.string(forKey: Keys.boundHostIp), Self.isAllowedHotspotHost(saved) {
            candidates.append(saved)
        }
        if let detectedGw = Self.localSubnetGatewayCandidate(), Self.isAllowedHotspotHost(detectedGw) {
            candidates.append(detectedGw)
        }
        candidates.append(contentsOf: knownHostAddresses.filter { Self.isAllowedHotspotHost($0) })
        let manual = manualHostIp.trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.isAllowedHotspotHost(manual) {
            candidates.append(manual)
        }
        // Standard Android SoftAP gateway fallbacks
        candidates.append(contentsOf: ["192.168.43.1", "192.168.49.1", "192.168.137.1", "192.168.225.1"])

        let unique = Array(NSOrderedSet(array: candidates).compactMap { $0 as? String })
        let localPrefix = Self.getLocalWiFiAddress().flatMap { addr -> String? in
            let parts = addr.split(separator: ".")
            return parts.count == 4 ? "\(parts[0]).\(parts[1]).\(parts[2])." : nil
        }
        let savedBoundIp = defaults.string(forKey: Keys.boundHostIp)
        let knownSet = Set(knownHostAddresses)
        let rank: (String) -> Int = { ip in
            if ip == savedBoundIp { return 0 }
            if let lp = localPrefix, ip.hasPrefix(lp) { return 1 }
            if knownSet.contains(ip) { return 2 }
            return 3
        }
        let priorityCandidates = unique.sorted { rank($0) < rank($1) }

        // Give a direct saved-IP or UDP beacon attempt a brief head start
        let hasDirectConnect = await MainActor.run { self.connectionState == .connecting }
        if hasDirectConnect {
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard !Task.isCancelled else { return }
            let alreadyConnected = await MainActor.run { self.connectionState == .connected && self.isSocketAlive }
            if alreadyConnected { return }
        }

        await withTaskGroup(of: String?.self) { group in
            var index = 0
            let batchSize = 20
            while index < priorityCandidates.count && !Task.isCancelled {
                if await MainActor.run(body: { self.connectionState == .connected && self.isSocketAlive }) {
                    group.cancelAll()
                    return
                }
                let slice = priorityCandidates[index..<min(index + batchSize, priorityCandidates.count)]
                index += batchSize
                for ip in slice {
                    group.addTask {
                        let reachable = await Self.tcpProbe(ip: ip, port: ActorConstants.wsPort, timeoutMs: 500)
                        return reachable ? ip : nil
                    }
                }
                for await found in group {
                    if let found {
                        await MainActor.run {
                            self.handleHostFound(found, bypassCooldown: true)
                        }
                        group.cancelAll()
                        return
                    }
                }
            }
        }

        guard !Task.isCancelled else { return }
        let stillDisconnected = !(connectionState == .connected && isSocketAlive) && connectionState != .connecting
        if stillDisconnected {
            if isBound && !isManualUnpair {
                // Keep retrying automatically every 2.0s until both phones are connected
                connectionState = .reconnecting
                statusDetail = "Waiting for Actual phone on Hotspot..."
                reconnectTask?.cancel()
                reconnectTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard let self, self.isBound, !self.isManualUnpair, !(self.connectionState == .connected && self.isSocketAlive) else { return }
                        self.startDiscovery()
                    }
                }
            } else if discoveredHostIp == nil {
                connectionState = .disconnected
                statusDetail = "Actual phone not found yet. Connect this iPhone to your Actual phone's Hotspot."
            }
        }
    }

    private func handleHostFound(_ ip: String, bypassCooldown: Bool = false) {
        guard Self.isAllowedHotspotHost(ip) else { return }
        if isSocketAlive && webSocketTask?.state == .running { return }
        // Don't kill an active connect handshake started less than 9.0s ago
        if connectionState == .connecting && Date().timeIntervalSince(connectStartedAt) < 9.0 { return }
        if !bypassCooldown, let failedAt = failedHostCooldown[ip], Date().timeIntervalSince(failedAt) < 2.5 {
            return
        }
        discoveredHostIp = ip
        manualHostIp = ip

        if isBound, let token = PeerConfigKeychain.loadBoundToken(), !token.isEmpty {
            connectWebSocket(address: ip, pin: nil, token: token)
        } else {
            connectionState = .foundNeedsPasscode
            statusDetail = "Found your Actual phone at \(ip)"
        }
    }

    func connectWithManualIp(_ ip: String) {
        let trimmed = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard Self.isAllowedHotspotHost(trimmed) else {
            errorBanner = "Enter your Actual phone's private Hotspot IP (e.g. 192.168.43.1 or 192.168.187.213)."
            return
        }
        errorBanner = nil
        discoveredHostIp = trimmed
        manualHostIp = trimmed
        if isBound, let token = PeerConfigKeychain.loadBoundToken(), !token.isEmpty {
            connectWebSocket(address: trimmed, pin: nil, token: token)
        } else {
            connectionState = .foundNeedsPasscode
            statusDetail = "Ready to pair with \(trimmed)"
        }
    }

    func submitPasscode(_ rawPin: String) {
        let pin = rawPin.filter(\.isNumber)
        guard pin.count == 6 else {
            errorBanner = "Enter the 6-digit passcode shown on your Actual phone."
            return
        }
        let target = discoveredHostIp
            ?? (!manualHostIp.trimmingCharacters(in: .whitespaces).isEmpty ? manualHostIp.trimmingCharacters(in: .whitespaces) : nil)

        guard let address = target, Self.isAllowedHotspotHost(address) else {
            errorBanner = "Connect to your Actual phone's Hotspot first (or enter its Hotspot IP)."
            return
        }
        errorBanner = nil
        connectWebSocket(address: address, pin: pin, token: nil)
    }

    func connectWebSocket(address: String, pin: String?, token: String?) {
        let cleanAddr = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isAllowedHotspotHost(cleanAddr),
              let url = URL(string: "ws://\(cleanAddr):\(ActorConstants.wsPort)") else {
            errorBanner = "Blocked non-Hotspot address. Connect to your Actual phone's Hotspot."
            connectionState = .disconnected
            return
        }

        closeSocketOnly()
        pendingPasscode = pin
        activeHostAddress = cleanAddr
        connectStartedAt = Date()
        consecutiveHeartbeatFailures = 0
        connectionState = .connecting
        statusDetail = "Connecting to Actual phone..."

        let task = urlSession.webSocketTask(with: url)
        // Allow up to 16 MB JSON payloads (default 1 MB drops large SMS/Contacts syncs and causes disconnect loops!)
        task.maximumMessageSize = 16 * 1024 * 1024
        self.webSocketTask = task
        task.resume()

        // Start receive loop before sending AUTH so replies are never missed
        receiveLoop(task: task, hostAddress: cleanAddr)

        // 12.0s handshake watchdog so Wi-Fi power-save wakeups finish cleanly without false disconnects
        connectWatchdogTask?.cancel()
        connectWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.webSocketTask === task, !(self.connectionState == .connected && self.isSocketAlive) else { return }
                self.failedHostCooldown[cleanAddr] = Date()
                self.handleSocketClosed(hostAddress: cleanAddr, task: task)
            }
        }

        signalingCipher = nil
        pendingAuth = (token: token, pin: pin)
        sendEnvelope(
            SignalingEnvelope(
                type: "HELLO",
                deviceId: deviceId,
                deviceName: UIDevice.current.name,
                role: "terminal",
                timestamp: Int64(Date().timeIntervalSince1970 * 1000),
                sigEncSupported: true
            )
        )
    }

    private func receiveLoop(task: URLSessionWebSocketTask, hostAddress: String) {
        task.receive { [weak self] result in
            guard let self else { return }
            Task { @MainActor in
                // Ignore callbacks from superseded/canceled sockets so they never kill a live connection
                guard self.webSocketTask === task else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .string(let text):
                        self.handleIncomingText(text, hostAddress: hostAddress)
                    case .data(let binary):
                        self.lastServerResponseAt = Date()
                        self.consecutiveHeartbeatFailures = 0
                        self.handleIncomingBinary(binary)
                    @unknown default:
                        break
                    }
                    self.receiveLoop(task: task, hostAddress: hostAddress)
                case .failure:
                    self.failedHostCooldown[hostAddress] = Date()
                    self.handleSocketClosed(hostAddress: hostAddress, task: task)
                }
            }
        }
    }

    private func handleIncomingText(_ text: String, hostAddress: String) {
        guard let data = text.data(using: .utf8),
              let outer = try? JSONDecoder().decode(SignalingEnvelope.self, from: data) else {
            return
        }
        let env: SignalingEnvelope
        if let cipher = signalingCipher {
            guard outer.type == "SIG_ENC",
                  let plain = cipher.decryptEnvelope(outer),
                  let plainData = plain.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode(SignalingEnvelope.self, from: plainData) else {
                return
            }
            env = decoded
        } else {
            guard outer.type == "HELLO" || outer.type == "AUTH_ERROR" || outer.type == "ERROR" else {
                return
            }
            env = outer
        }
        lastServerResponseAt = Date()
        consecutiveHeartbeatFailures = 0

        // Self-heal: receiving any authenticated message proves this socket is live and connected
        if isBound && activeSessionToken != nil && env.type != "HELLO" && env.type != "AUTH_ERROR" && env.type != "AUTH_OK" {
            if !isSocketAlive || connectionState != .connected {
                connectWatchdogTask?.cancel()
                connectWatchdogTask = nil
                beaconListener?.stop()
                beaconListener = nil
                discoveryProbeTask?.cancel()
                discoveryProbeTask = nil
                isSocketAlive = true
                connectionState = .connected
                statusDetail = "Ready"
                errorBanner = nil
                reconnectAttempt = 0
                startHeartbeat()
                startAutoSyncLoop()
            }
        }

        switch env.type {
        case "HELLO":
            guard let auth = pendingAuth else { return }
            guard env.sigEncSupported == true,
                  let gPub = env.sigPubKey, !gPub.isEmpty,
                  let gSalt = env.sigSalt, !gSalt.isEmpty else {
                pendingAuth = nil
                connectionState = .disconnected
                statusDetail = "Encryption required"
                errorBanner = "Please update both apps to enable encrypted signaling."
                return
            }
            guard let cipher = SignalingCipher.acceptGatewayHandshake(gatewayPubB64: gPub, saltB64: gSalt) else {
                pendingAuth = nil
                return
            }
            let innerAuth = SignalingEnvelope(
                type: "AUTH",
                deviceId: deviceId,
                deviceName: UIDevice.current.name,
                role: "terminal",
                token: auth.token,
                pin: auth.pin
            )
            guard let innerData = try? JSONEncoder().encode(innerAuth),
                  let innerJson = String(data: innerData, encoding: .utf8),
                  let wrapped = cipher.encryptEnvelope(innerJson, wrapperType: "AUTH", includeClientPubKey: true),
                  let wireData = try? JSONEncoder().encode(wrapped),
                  let wireJson = String(data: wireData, encoding: .utf8) else {
                pendingAuth = nil
                return
            }
            signalingCipher = cipher
            pendingAuth = nil
            webSocketTask?.send(.string(wireJson)) { _ in }

        case "AUTH_OK":
            // Stop concurrent discovery and connect watchdog once authenticated
            connectWatchdogTask?.cancel()
            connectWatchdogTask = nil
            beaconListener?.stop()
            beaconListener = nil
            discoveryProbeTask?.cancel()
            discoveryProbeTask = nil
            failedHostCooldown.removeAll()

            let incomingToken = (env.sessionToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let token = incomingToken.isEmpty ? (PeerConfigKeychain.loadBoundToken() ?? "") : incomingToken
            guard !token.isEmpty else {
                connectionState = .wrongPasscode
                statusDetail = "Invalid pairing response"
                errorBanner = "Your Android phone returned an empty session key. Please update both apps and try pairing again."
                return
            }
            activeSessionToken = token
            pendingPasscode = nil
            defaults.set(true, forKey: Keys.isBound)
            defaults.set(hostAddress, forKey: Keys.boundHostIp)
            PeerConfigKeychain.saveBoundToken(token)
            defaults.removeObject(forKey: Keys.boundToken)
            isBound = true
            discoveredHostIp = hostAddress
            persistPeerConfigToKeychain()
            reconnectAttempt = 0
            isSocketAlive = true
            lastServerResponseAt = Date()
            connectionState = .connected
            statusDetail = "Ready"
            errorBanner = nil
            audioStatusNote = nil
            if let codec = env.codec { activeAudioCodec = codec }
            if let sec = env.securityHardened { securityHardened = sec }
            if defaults.object(forKey: Keys.voiceBoostPercent) != nil {
                sendEnvelope(
                    SignalingEnvelope(
                        type: "SET_VOICE_BOOST",
                        deviceId: deviceId,
                        voiceBoostPercent: voiceBoostPercent
                    )
                )
            } else if let boost = env.voiceBoostPercent {
                voiceBoostPercent = min(max(boost, 100), 200)
            }
            if let serverBlocked = env.blockedNumbers {
                blockedNumbers = serverBlocked
                defaults.set(serverBlocked, forKey: Keys.blockedNumbers)
            }
            if let hsSsid = env.hotspotSsid, !hsSsid.isEmpty {
                updateAndroidHotspotCredentials(ssid: hsSsid, password: env.hotspotPassword ?? androidHotspotPassword)
            }
            if let mp = env.mirrorPort, mp > 0 && mp <= 65535 {
                mirrorPort = UInt16(mp)
            }
            startHeartbeat()
            sendHeartbeatProbe()
            startAutoSyncLoop()
            NotificationHelper.shared.requestAuthorization()
            ensureMicrophonePermission()
            BackgroundKeepAlive.shared.setEnabled(keepAliveWhileLocked && callState == .idle)
            if pendingHangupOnReconnect {
                let reqId = pendingHangupRequestId
                sendEnvelope(SignalingEnvelope(type: "HANGUP", deviceId: deviceId, requestId: reqId, reason: "delayed_hangup"))
                clearPendingHangup()
            }
            // Keep live calls crystal-clear on reconnect: only sync deltas when idle.
            if callState == .idle {
                if !hasSyncedContactsOnce {
                    sendEnvelope(SignalingEnvelope(type: "SYNC_CONTACTS", deviceId: deviceId))
                }
                sendDeltaSmsRequest()
                sendDeltaCallLogRequest()
                lastFullSyncAt = Date()
            } else {
                pendingPostCallSync = true
            }
            applySharedControlStateIfNewer()
            let hadPendingWidgetCmds = !SharedWidgetStore.peekPendingCommands().isEmpty
            consumePendingWidgetControlCommands()
            if !hadPendingWidgetCmds {
                requestDeviceState()
                syncControlWidgetSnapshot(forceReload: true)
            }

        case "AUTH_ERROR":
            pendingPasscode = nil
            if isBound {
                // Keep saved pairing intact instead of wiping silently on a single rejection;
                // user can retry or unpair explicitly if they reset pairing on the Android phone.
                reconnectTask?.cancel()
                connectionState = .wrongPasscode
                statusDetail = "Pairing key rejected"
                errorBanner = env.message ?? "Your Android phone rejected the saved pairing key. Tap Unpair to pair again with the 6-digit code."
            } else {
                connectionState = .wrongPasscode
                statusDetail = "Passcode did not match"
                errorBanner = env.message ?? "Wrong passcode. Check your Actual phone and try again."
            }

        case "HOST_STATUS":
            if let devId = env.deviceId, !devId.isEmpty {
                peerDeviceId = devId
                defaults.set(devId, forKey: Keys.peerDeviceId)
            }
            if let devName = env.deviceName, !devName.isEmpty {
                peerDeviceName = devName
                defaults.set(devName, forKey: Keys.peerDeviceName)
            }
            if let vName = env.appVersionName, !vName.isEmpty {
                peerAppVersionName = vName
            }
            if let vCode = env.appVersionCode, vCode > 0 {
                peerAppVersionCode = vCode
            }
            if let boost = env.voiceBoostPercent, defaults.object(forKey: Keys.voiceBoostPercent) == nil {
                voiceBoostPercent = min(max(boost, 100), 200)
            }
            var discovered: [String] = env.knownAddresses ?? []
            if let lip = env.localIp, !lip.isEmpty { discovered.append(lip) }
            if let active = activeHostAddress, !active.isEmpty { discovered.append(active) }
            rememberKnownAddresses(discovered)
            persistPeerConfigToKeychain()
            if let slots = env.simSlots, !slots.isEmpty {
                self.simSlots = slots
                if !slots.contains(where: { $0.slotIndex == selectedSimSlot && $0.ready }),
                   let readySlot = slots.first(where: \.ready) {
                    selectedSimSlot = readySlot.slotIndex
                }
            } else if let carrier = env.simCarrier {
                self.simSlots = [
                    SimSlotInfo(
                        slotIndex: 0,
                        label: "SIM 1",
                        carrier: carrier,
                        ready: env.simReady ?? true,
                        signalBars: (env.simReady ?? true) ? 4 : 0,
                        networkType: "LTE",
                        accountId: nil
                    )
                ]
            }
            syncControlWidgetSnapshot()
            consumePendingWidgetControlCommands()

        case "CALL_STATE":
            let nextState = RemoteCallState(rawValue: env.state ?? "IDLE") ?? .idle
            let prevState = callState
            // Never open the Call Interface screen if disconnected, mid-disconnect, or right after user hung up
            if (nextState == .dialing || nextState == .ringing || nextState == .active) &&
                (!isSocketAlive || connectionState != .connected || pendingHangupOnReconnect) {
                return
            }
            if let slot = env.simSlot {
                selectedSimSlot = slot
            }
            if let dir = env.direction {
                callDirection = dir
            }
            if let reqId = env.requestId {
                activeRequestId = reqId
            }
            // Verify number: only accept number update when non-empty and not replacing a live outgoing call unexpectedly
            if let num = env.number, !num.isEmpty {
                if prevState == .idle || callDirection == "in" || activeNumber.isEmpty || Self.phoneMatchKey(num) == Self.phoneMatchKey(activeNumber) {
                    activeNumber = num
                }
            }

            if nextState == .ringing && callDirection == "in" && prevState != .ringing {
                callStartedAt = Date()
                callState = .ringing
                BackgroundKeepAlive.shared.pauseForCall()
                // Immediately acknowledge so Actual Android phone stays silent instead of falling back to local ring
                sendEnvelope(
                    SignalingEnvelope(
                        type: "INCOMING_ACK",
                        deviceId: deviceId,
                        number: activeNumber,
                        simSlot: selectedSimSlot,
                        requestId: activeRequestId
                    )
                )
                let callerLabel = contactName(for: activeNumber) ?? activeNumber
                NotificationHelper.shared.stopPreview()
                isPreviewingRingtone = false
                if callKitEnabled {
                    applyRingtoneToCallKit()
                    callKit.reportIncomingCall(handle: activeNumber, displayName: callerLabel) { [weak self] error in
                        Task { @MainActor in
                            guard let self else { return }
                            guard self.callState == .ringing && self.callDirection == "in" else { return }
                            // Always ring audibly via AVAudioPlayer when app is active (local CallKit without PushKit
                            // frequently stays silent). Background calls use CallKit's native ringtone without interruption.
                            if UIApplication.shared.applicationState == .active || error != nil {
                                NotificationHelper.shared.startRingtone(
                                    vibrate: self.vibrateForIncomingCall && error != nil,
                                    ringtonePreset: self.ringtonePreset,
                                    customFileName: self.customRingtoneFileName,
                                    vibratePattern: self.incomingVibratePattern
                                )
                            }
                            if error != nil {
                                NotificationHelper.shared.notifyIncomingCall(
                                    caller: callerLabel,
                                    simLabel: "SIM \(self.selectedSimSlot + 1)",
                                    ringtonePreset: self.ringtonePreset,
                                    customFileName: self.customRingtoneFileName
                                )
                            }
                        }
                    }
                } else {
                    if UIApplication.shared.applicationState == .active {
                        NotificationHelper.shared.startRingtone(
                            vibrate: vibrateForIncomingCall,
                            ringtonePreset: ringtonePreset,
                            customFileName: customRingtoneFileName,
                            vibratePattern: incomingVibratePattern
                        )
                    }
                    NotificationHelper.shared.notifyIncomingCall(
                        caller: callerLabel,
                        simLabel: "SIM \(selectedSimSlot + 1)",
                        ringtonePreset: ringtonePreset,
                        customFileName: customRingtoneFileName
                    )
                }
            } else if nextState == .active {
                NotificationHelper.shared.stopRingtone()
                NotificationHelper.shared.clearIncomingCallNotification()
                BackgroundKeepAlive.shared.pauseForCall()
                if prevState != .active || callStartedAt == Date.distantPast {
                    callStartedAt = Date()
                    callDurationSec = 0
                }
                callState = .active
                if !didBuzzForCall {
                    didBuzzForCall = true
                    CallHaptics.callConnected()
                }
                if callDirection == "out" && prevState != .active {
                    callKit.reportOutgoingCallConnected()
                }
                startAudioBridgeIfNeeded(udpPort: ActorConstants.udpPort, forceRestart: false)
                audioBridge?.ensureEngineRunning(speakerOn: speakerOn)
                audioBridge?.setMuted(muted)
                if audioBridge?.isReceivingPackets == true && (audioStatusNote == "Connecting voice audio..." || audioStatusNote == "Live ringback / carrier audio") {
                    audioStatusNote = nil
                }
                if prevState != .active || durationTask == nil {
                    startCallTimer(resetStartTime: false)
                }
            } else if nextState == .idle || nextState == .ended || nextState == .failed {
                clearPendingHangup()
                NotificationHelper.shared.stopRingtone()
                NotificationHelper.shared.clearIncomingCallNotification()
                NotificationHelper.shared.clearOngoingCallNotification()
                callKit.reportCallEnded(reason: nextState == .failed ? .failed : .remoteEnded)
                if prevState != .idle {
                    if nextState == .failed {
                        CallHaptics.callFailed()
                    } else {
                        CallHaptics.callEnded()
                    }
                }
                let wasIncomingMissed = (callDirection == "in" && prevState == .ringing)
                if wasIncomingMissed && !activeNumber.isEmpty {
                    missedCallsCount += 1
                    syncAppBadge()
                    NotificationHelper.shared.notifyMissedCall(
                        caller: contactName(for: activeNumber) ?? activeNumber,
                        simLabel: "SIM \(selectedSimSlot + 1)",
                        badgeCount: currentBadgeCount
                    )
                }
                if !activeNumber.isEmpty && (prevState == .active || prevState == .dialing || prevState == .ringing) {
                    let callType = wasIncomingMissed ? "missed" : (callDirection == "in" ? "incoming" : "outgoing")
                    recordRecent(number: activeNumber, simSlot: selectedSimSlot, duration: callDurationSec, callType: callType)
                }
                stopCallTimer()
                audioBridge?.stop()
                audioBridge = nil
                activeAudioBridgePort = nil
                audioStatusNote = nil
                muted = false
                speakerOn = false
                isOnHold = false
                isRecording = false
                isCallMinimized = false
                waitingNumber = nil
                waitingRequestId = nil
                callKit.isSpeakerOn = false
                callDurationSec = 0
                callStartedAt = Date.distantPast
                didBuzzForCall = false
                callDirection = "out"
                activeRequestId = nil
                activeNumber = ""
                callState = .idle
                triggerDialCooldown()
                if isBound && keepAliveWhileLocked {
                    BackgroundKeepAlive.shared.resumeAfterCall()
                }
                if nextState == .failed {
                    errorBanner = env.reason ?? "Call could not be completed."
                }
                flushPendingPostCallSyncIfNeeded()
            } else {
                callState = nextState
                if nextState == .dialing || nextState == .ringing {
                    didBuzzForCall = false
                }
                if nextState == .dialing && callDirection == "out" {
                    startAudioBridgeIfNeeded(udpPort: ActorConstants.udpPort, forceRestart: false)
                }
            }

        case "USSD_STATE":
            let code = env.ussdCode ?? ussdSession?.code ?? ""
            let state = env.state ?? "response"
            let message = env.message ?? (state == "running" ? "Running \(code)..." : "Done")
            let slot = env.simSlot ?? selectedSimSlot
            let reqId = env.requestId
            let canReply = env.canReply ?? (state == "menu")
            let canCancel = env.canCancel ?? canReply

            // Ignore stale responses for USSD requests the user already closed/cancelled
            if let reqId, cancelledUssdRequestIds.contains(reqId) {
                return
            }
            if let activeId = activeUssdRequestId, let reqId, reqId != activeId {
                return
            }

            if state == "running" || state == "menu" {
                if let reqId, !reqId.isEmpty {
                    activeUssdRequestId = reqId
                }
                ussdTimeoutTask?.cancel()
                let waitSec: UInt64 = (state == "menu") ? 60 : 45
                let expectedReqId = activeUssdRequestId
                ussdTimeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: waitSec * 1_000_000_000)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        guard let self,
                              self.activeUssdRequestId == expectedReqId,
                              self.ussdSession?.status == "running" || self.ussdSession?.status == "menu" else { return }
                        self.activeUssdRequestId = nil
                        self.ussdSession = UssdSessionState(
                            code: code,
                            status: "error",
                            message: "Carrier USSD session timed out. Dial \(code) again.",
                            simSlot: slot,
                            requestId: expectedReqId,
                            canReply: false,
                            canCancel: false
                        )
                    }
                }
            } else {
                ussdTimeoutTask?.cancel()
                ussdTimeoutTask = nil
                activeUssdRequestId = nil
            }

            // Never pop a USSD modal over an active or ringing phone call; send a quiet notification instead
            if callState != .idle {
                if state == "response" || state == "error" || state == "menu" {
                    NotificationHelper.shared.notifyUssd(code: code, text: message)
                }
                return
            }

            ussdSession = UssdSessionState(
                code: code,
                status: state,
                message: message,
                simSlot: slot,
                requestId: reqId,
                canReply: canReply,
                canCancel: canCancel
            )
            if state == "response" || state == "error" {
                NotificationHelper.shared.notifyUssd(code: code, text: message)
            }

        case "AUDIO_START":
            let alreadyFlowing = (audioBridge?.isReceivingPackets == true)
            if let hal = env.audioHalStatus {
                switch hal {
                case "NO_ROOT_PRIVILEGE":
                    audioStatusNote = "Install & reboot Magisk Audio Helper on Actual phone for voice."
                case "UNSUPPORTED_VOICE_CALL_SOURCE":
                    audioStatusNote = "Actual phone ROM blocked call audio capture."
                case "UNSUPPORTED_TELEPHONY_SINK":
                    audioStatusNote = "Listening enabled (ROM lacks mic uplink sink)."
                default:
                    if !alreadyFlowing {
                        audioStatusNote = "Connecting voice audio..."
                    } else if audioStatusNote == "Connecting voice audio..." {
                        audioStatusNote = nil
                    }
                }
            } else if !alreadyFlowing {
                audioStatusNote = "Connecting voice audio..."
            } else if audioStatusNote == "Connecting voice audio..." {
                audioStatusNote = nil
            }
            let udpPort = UInt16(env.udpPort ?? Int(ActorConstants.udpPort))
            startAudioBridgeIfNeeded(udpPort: udpPort, forceRestart: false)
            audioBridge?.ensureEngineRunning(speakerOn: speakerOn)

        case "AUDIO_STOP":
            audioBridge?.stop()
            audioBridge = nil
            activeAudioBridgePort = nil
            audioStatusNote = nil

        case "CONTACTS_DATA":
            guard !hasSyncedContactsOnce || pendingManualContactUpdate else { break }
            let incoming = env.contacts ?? []
            let onlyAddNew = hasSyncedContactsOnce
            let added = mergeContacts(incoming, onlyAddNew: onlyAddNew)
            let isFirstSync = !hasSyncedContactsOnce
            hasSyncedContactsOnce = true
            pendingManualContactUpdate = false
            defaults.set(true, forKey: Keys.contactsSyncedOnce)
            if isFirstSync {
                contactStatusMessage = "Saved \(contacts.count) contacts from Actual phone."
            } else if added > 0 {
                contactStatusMessage = "Added \(added) new contacts (\(contacts.count) total)."
            } else {
                contactStatusMessage = "Contacts are up to date (\(contacts.count) total)."
            }

        case "SMS_HISTORY":
            mergeSmsHistory(env.messages ?? [])

        case "CALL_LOG_DATA":
            let incoming = env.callLogs ?? []
            if !incoming.isEmpty {
                let mergedLogs: [RecentCallEntry]
                if env.isDelta == true {
                    var byId: [String: RecentCallEntry] = [:]
                    for existing in recents { byId[existing.id] = existing }
                    for item in incoming { byId[item.id] = item }
                    mergedLogs = Array(byId.values)
                } else {
                    mergedLogs = incoming
                }
                let sorted = mergedLogs.sorted { ($0.timestampMs ?? 0) > ($1.timestampMs ?? 0) }
                recents = sorted
                if let maxTs = sorted.compactMap(\.timestampMs).max() {
                    updateCallLogSyncCursor(maxTs)
                }
                let toSave = Array(sorted.prefix(500))
                recentsPersistTask?.cancel()
                recentsPersistTask = Task.detached(priority: .utility) {
                    if let encoded = try? JSONEncoder().encode(toSave) {
                        UserDefaults.standard.set(encoded, forKey: Keys.recents)
                    }
                }
            }

        case "SMS_SENT":
            if let msg = env.smsMessage {
                smsMutationEpoch &+= 1
                let reqKey = env.requestId ?? msg.requestId ?? ""
                let prevStatus = smsMessages.first(where: {
                    (!reqKey.isEmpty && ($0.id == "out-\(reqKey)" || $0.requestId == reqKey)) || $0.id == msg.id
                })?.status
                if !reqKey.isEmpty {
                    smsMessages.removeAll { $0.id == "out-\(reqKey)" || $0.requestId == reqKey }
                }
                var resolved = msg
                if prevStatus == "delivered" && resolved.status == "sent" {
                    resolved.status = "delivered"
                    resolved.error = nil
                } else if resolved.status == "sent" || resolved.status == "delivered" {
                    resolved.error = nil
                }
                upsertSms(resolved)
            }
            if env.success == false {
                let target = env.smsMessage?.address ?? "recipient"
                errorBanner = env.message ?? "Message failed to send. Tap Retry on the message."
                NotificationHelper.shared.notifySmsFailed(recipient: contactName(for: target) ?? target)
            }

        case "SMS_STATUS":
            if let reqId = env.requestId, let dStatus = env.deliveryStatus {
                if let idx = smsMessages.firstIndex(where: { $0.requestId == reqId || $0.id == "out-\(reqId)" }) {
                    smsMutationEpoch &+= 1
                    smsMessages[idx].status = dStatus
                    if dStatus == "sent" || dStatus == "delivered" {
                        smsMessages[idx].error = nil
                    } else if let err = env.message {
                        smsMessages[idx].error = err
                    }
                    persistSms()
                }
            }

        case "CALL_WAITING":
            waitingNumber = env.waitingNumber
            waitingRequestId = env.waitingRequestId

        case "CALL_SILENCED":
            NotificationHelper.shared.stopRingtone()
            isRingerSilenced = true

        case "RECORDING_STATE":
            if let rec = env.recording { isRecording = rec }
            if let recId = env.recordingId, !recId.isEmpty {
                let metaNumber = (env.number?.isEmpty == false) ? env.number! : activeNumber
                let metaDir = (env.direction?.isEmpty == false) ? env.direction! : callDirection
                if !metaNumber.isEmpty {
                    pendingRecordingMetaById[recId] = (number: metaNumber, direction: metaDir)
                }
                if env.recording == false {
                    enqueueAutoDownloadRecording(recId)
                }
            }
            if let list = env.recordings {
                recordings = list
                if env.recording == false, let latest = list.max(by: { $0.timestampMs < $1.timestampMs }) {
                    if pendingRecordingMetaById[latest.id] == nil && !latest.number.isEmpty {
                        pendingRecordingMetaById[latest.id] = (number: latest.number, direction: latest.direction)
                    }
                    enqueueAutoDownloadRecording(latest.id)
                }
            }

        case "RECORDINGS_DATA":
            if let list = env.recordings {
                recordings = list
                for rec in list {
                    if let local = localRecordingURL(for: rec.id) {
                        downloadedRecordingURLs[rec.id] = local
                    }
                }
            }

        case "RECORDING_FILE":
            let recId = env.recordingId ?? ""
            if downloadingRecordingId == recId {
                downloadingRecordingId = nil
            }
            guard env.success == true,
                  !recId.isEmpty,
                  let b64 = env.recordingBase64,
                  !b64.isEmpty else {
                recordingStatusMessage = "Could not download recording from Android phone."
                drainAutoDownloadRecordingQueue()
                break
            }
            let meta = pendingRecordingMetaById.removeValue(forKey: recId)
            let listedRec = recordings.first(where: { $0.id == recId })
            let rawNum = meta?.number ?? listedRec?.number ?? ""
            let displayLabel = rawNum.isEmpty ? "" : (contactName(for: rawNum) ?? rawNum)
            let recDate: Date = {
                if let ms = listedRec?.timestampMs, ms > 0 {
                    return Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
                }
                return Date()
            }()
            let savedName = Self.friendlyRecordingFilename(
                label: displayLabel,
                number: rawNum,
                date: recDate,
                fallbackId: recId
            )
            Task.detached(priority: .utility) { [weak self] in
                guard let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
                      let dir = Self.recordingsDirectory() else {
                    await MainActor.run {
                        self?.recordingStatusMessage = "Recording file was unreadable."
                        self?.drainAutoDownloadRecordingQueue()
                    }
                    return
                }
                let fileURL = dir.appendingPathComponent(savedName)
                do {
                    try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    await MainActor.run {
                        self?.downloadedRecordingURLs[recId] = fileURL
                        self?.recordingStatusMessage = "Saved to Files → Simple Call → Recordings"
                        self?.refreshLocalRecordings()
                        self?.drainAutoDownloadRecordingQueue()
                    }
                } catch {
                    await MainActor.run {
                        self?.recordingStatusMessage = "Could not save recording on iPhone."
                        self?.drainAutoDownloadRecordingQueue()
                    }
                }
            }

        case "BLOCKED_LIST":
            if let list = env.blockedNumbers {
                blockedNumbers = list
                defaults.set(list, forKey: Keys.blockedNumbers)
            }

        case "DEVICE_STATE":
            deviceControlBusy = false
            let now = Date()
            let respReqId = env.requestId
            // Drop expired override locks
            pendingControlOverrides = pendingControlOverrides.filter { $0.value.expiresAt > now }

            func shouldAccept(_ key: String) -> Bool {
                guard let pending = pendingControlOverrides[key] else { return true }
                if let respReqId, respReqId == pending.reqId {
                    pendingControlOverrides.removeValue(forKey: key)
                    return true
                }
                return false
            }

            var updated = remoteDeviceState
            if let v = env.mobileDataEnabled, shouldAccept("mobile_data") { updated.mobileDataEnabled = v }
            if let v = env.dataSimSlot, shouldAccept("data_sim") { updated.dataSimSlot = v }
            if let v = env.hotspotEnabled, shouldAccept("hotspot") { updated.hotspotEnabled = v }
            if let hsSsid = env.hotspotSsid, !hsSsid.isEmpty {
                updated.hotspotSsid = hsSsid
                updated.hotspotPassword = env.hotspotPassword ?? updated.hotspotPassword
                if hsSsid != androidHotspotSsid || (env.hotspotPassword ?? androidHotspotPassword) != androidHotspotPassword {
                    updateAndroidHotspotCredentials(ssid: hsSsid, password: env.hotspotPassword ?? androidHotspotPassword)
                }
            }
            if let band = env.hotspotBand, !band.isEmpty {
                updated.hotspotBand = band
            }
            if let v = env.wifiEnabled, shouldAccept("wifi") { updated.wifiEnabled = v }
            if let wSsid = env.wifiSsid {
                updated.wifiSsid = wSsid.isEmpty ? nil : wSsid
            } else if updated.wifiEnabled == false {
                updated.wifiSsid = nil
            }
            if let src = env.internetSource, !src.isEmpty {
                updated.internetSource = src
            }
            if let v = env.bluetoothEnabled, shouldAccept("bluetooth") { updated.bluetoothEnabled = v }
            if let v = env.airplaneModeEnabled, shouldAccept("airplane_mode") { updated.airplaneModeEnabled = v }
            if let v = env.flashlightEnabled, shouldAccept("flashlight") { updated.flashlightEnabled = v }
            if let v = env.ringerMode, shouldAccept("ringer_mode") { updated.ringerMode = v }
            if let maxV = env.ringMaxVolume, maxV > 0 { updated.ringMaxVolume = maxV }
            if let v = env.ringVolume, shouldAccept("volume_ring") { updated.ringVolume = max(0, min(updated.ringMaxVolume, v)) }
            if let maxV = env.mediaMaxVolume, maxV > 0 { updated.mediaMaxVolume = maxV }
            if let v = env.mediaVolume, shouldAccept("volume_media") { updated.mediaVolume = max(0, min(updated.mediaMaxVolume, v)) }
            if let maxV = env.alarmMaxVolume, maxV > 0 { updated.alarmMaxVolume = maxV }
            if let v = env.alarmVolume, shouldAccept("volume_alarm") { updated.alarmVolume = max(0, min(updated.alarmMaxVolume, v)) }
            if let maxV = env.callMaxVolume, maxV > 0 { updated.callMaxVolume = maxV }
            if let v = env.callVolume, shouldAccept("volume_call") { updated.callVolume = max(1, min(updated.callMaxVolume, v)) }
            if let v = env.batteryPercent { updated.batteryPercent = v }
            if let v = env.batteryCharging { updated.batteryCharging = v }
            if let v = env.screenOn { updated.screenOn = v }
            if let msg = env.message, !msg.isEmpty {
                updated.lastStatusMessage = msg
                updated.lastStatusOk = env.success ?? true
            }
            updated.lastUpdatedAt = now
            remoteDeviceState = updated
            syncControlWidgetSnapshot()

        case "WIFI_LIST":
            var updated = remoteDeviceState
            updated.wifiScanning = false
            if let nets = env.wifiNetworks {
                updated.wifiNetworks = nets
            }
            if let wSsid = env.wifiSsid {
                updated.wifiSsid = wSsid.isEmpty ? nil : wSsid
            }
            if let band = env.hotspotBand, !band.isEmpty {
                updated.hotspotBand = band
            }
            if let src = env.internetSource, !src.isEmpty {
                updated.internetSource = src
            }
            if let msg = env.message, !msg.isEmpty {
                updated.lastStatusMessage = msg
                updated.lastStatusOk = env.success ?? true
            }
            updated.lastUpdatedAt = Date()
            remoteDeviceState = updated
            syncControlWidgetSnapshot()

        case "AUDIO_CHIP_DIAGNOSTICS_CHUNK":
            handleAudioChipDiagnosticsChunk(env)

        case "WIFI_TECH_DIAGNOSTICS_CHUNK":
            handleWifiTechDiagnosticsChunk(env)

        case "SCREEN_MIRROR_STATE":
            if let active = env.mirrorActive {
                mirrorActive = active
            }
            if let mp = env.mirrorPort, mp > 0 && mp <= 65535 {
                let nextPort = UInt16(mp)
                mirrorPort = nextPort
                if mirrorActive && !mirrorTcpConnected {
                    connectMirrorTcp(port: nextPort)
                }
            }
            if let q = env.screenQuality, !q.isEmpty {
                mirrorQuality = q
            }
            if let w = env.screenWidth, let h = env.screenHeight, w > 0, h > 0 {
                mirrorResolution = CGSize(width: w, height: h)
            }
            if let msg = env.message {
                mirrorStatusMessage = msg
            }

        case "APK_UPDATE_READY":
            apkUploadInProgress = false
            apkUploadProgress = 1.0
            apkUpdateError = false
            apkUpdateStatus = env.message ?? "APK verified and ready to install."
            if let reqId = env.requestId,
               let pkg = env.apkPackageName,
               let vName = env.appVersionName,
               let vCode = env.appVersionCode {
                stagedApkUpdate = StagedApkUpdateInfo(
                    requestId: reqId,
                    fileName: env.apkFileName ?? "update.apk",
                    packageName: pkg,
                    versionName: vName,
                    versionCode: vCode,
                    sizeBytes: env.apkSizeBytes ?? 0,
                    currentVersionName: peerAppVersionName.isEmpty ? nil : peerAppVersionName,
                    currentVersionCode: peerAppVersionCode > 0 ? peerAppVersionCode : nil
                )
            }

        case "APK_INSTALL_STATUS":
            if let p = env.apkProgress {
                apkUploadProgress = p
            }
            let ok = env.success ?? true
            apkUpdateError = !ok
            if !ok {
                apkUploadTask?.cancel()
                apkUploadInProgress = false
                stagedApkUpdate = nil
            } else {
                // Ensure pairing remains marked trusted so reconnect runs automatically without any passcode
                isManualUnpair = false
                defaults.set(true, forKey: Keys.isBound)
                persistPeerConfigToKeychain()
                reconnectAttempt = 0
                if connectionState != .connected || !isSocketAlive {
                    startDiscovery()
                }
            }
            if let msg = env.message, !msg.isEmpty {
                apkUpdateStatus = msg
            }

        case "SMS_RECEIVED":
            let from = env.from ?? "Message"
            if isBlocked(from) { return }
            let body = env.preview ?? env.body ?? ""
            let ts = env.timestamp ?? Int64(Date().timeIntervalSince1970 * 1000)
            let slot = env.simSlot ?? selectedSimSlot
            let incomingEntry = SmsMessageEntry(
                id: "in-\(ts)-\(from)",
                address: from,
                body: body,
                direction: "in",
                timestamp: ts,
                simSlot: slot,
                status: "sent"
            )
            let isNew = upsertSms(incomingEntry)
            recordSeenSms(incomingEntry)
            updateSmsSyncCursor(ts)
            if isNew {
                let incomingKey = Self.threadMatchKey(from)
                let isLocked = isThreadKeyLocked(incomingKey)
                var detectedOtp: DetectedOtp? = nil
                if !isLocked, let code = OtpExtractor.extractCode(from: body, sender: from) {
                    let brand = OtpExtractor.brandName(for: from, body: body)
                    if autoCopyOtp {
                        UIPasteboard.general.string = code
                        let generator = UINotificationFeedbackGenerator()
                        generator.notificationOccurred(.success)
                    }
                    let otp = DetectedOtp(
                        id: "otp-\(ts)-\(code)",
                        code: code,
                        brand: brand,
                        sender: from,
                        timestamp: ts,
                        copiedAutomatically: autoCopyOtp
                    )
                    latestOtp = otp
                    detectedOtp = otp
                }
                let senderDisplay = contactName(for: from) ?? from
                let sameThreadOpen = !incomingKey.isEmpty && activeThreadKey == incomingKey && (!isLocked || isLockedChatsUnlocked)
                if sameThreadOpen {
                    if ts > (lastReadTimestampByThread[incomingKey] ?? 0) {
                        lastReadTimestampByThread[incomingKey] = ts
                        persistLastReadByThread()
                    }
                    if manuallyUnreadThreadKeys.remove(incomingKey) != nil {
                        persistManuallyUnreadThreads()
                    }
                } else if !incomingKey.isEmpty && (lastReadTimestampByThread[incomingKey] ?? 0) >= ts {
                    // Protect new incoming SMS from being hidden as read if iPhone/Android clocks differ.
                    if manuallyUnreadThreadKeys.insert(incomingKey).inserted {
                        persistManuallyUnreadThreads()
                    }
                }
                recomputeUnreadMessagesCount()
                NotificationHelper.shared.notifySms(
                    senderDisplay: senderDisplay,
                    senderAddress: from,
                    body: body,
                    simSlot: slot,
                    badgeCount: currentBadgeCount,
                    otp: detectedOtp,
                    smsTonePreset: smsTonePreset,
                    isLocked: isLocked
                )
            }

        case "ERROR":
            errorBanner = env.message ?? "Unable to complete request."

        default:
            break
        }
    }

    private func handleSocketClosed(hostAddress: String, task: URLSessionWebSocketTask? = nil) {
        if let task, self.webSocketTask !== task {
            return
        }
        isSocketAlive = false
        mirrorActive = false
        mirrorFps = 0
        syncControlWidgetSnapshot()
        if apkUploadInProgress {
            apkUploadTask?.cancel()
            apkUploadInProgress = false
            apkUpdateError = true
            apkUpdateStatus = "Connection lost during APK transfer."
        }
        connectWatchdogTask?.cancel()
        connectWatchdogTask = nil
        lastServerResponseAt = .distantPast
        heartbeatTask?.cancel()
        autoSyncTask?.cancel()

        if callState != .idle {
            NotificationHelper.shared.stopRingtone()
            NotificationHelper.shared.clearIncomingCallNotification()
            NotificationHelper.shared.clearOngoingCallNotification()
            audioBridge?.stop()
            audioBridge = nil
            activeAudioBridgePort = nil
            callKit.reportCallEnded(reason: .failed)
            CallHaptics.callFailed()
            if !activeNumber.isEmpty {
                recordRecent(number: activeNumber, simSlot: selectedSimSlot, duration: callDurationSec, callType: callDirection == "in" ? "missed" : "outgoing")
            }
            stopCallTimer()
            muted = false
            speakerOn = false
            callKit.isSpeakerOn = false
            callState = .idle
            callDirection = "out"
            callDurationSec = 0
            activeRequestId = nil
            activeNumber = ""
            audioStatusNote = nil
            triggerDialCooldown()
            errorBanner = "Connection lost — call ended on both phones."
            if isBound && keepAliveWhileLocked {
                BackgroundKeepAlive.shared.resumeAfterCall()
            }
        } else {
            NotificationHelper.shared.stopRingtone()
            NotificationHelper.shared.clearIncomingCallNotification()
            NotificationHelper.shared.clearOngoingCallNotification()
            audioBridge?.stop()
            audioBridge = nil
            activeAudioBridgePort = nil
            callKit.reportCallEnded(reason: .failed)
            if isBound && keepAliveWhileLocked {
                BackgroundKeepAlive.shared.resumeAfterCall()
            }
        }

        // Mark any in-flight 'sending' SMS as 'failed' so Retry appears cleanly
        var updatedSending = false
        for idx in smsMessages.indices where smsMessages[idx].status == "sending" {
            smsMessages[idx].status = "failed"
            smsMessages[idx].error = "Connection interrupted — tap Retry"
            updatedSending = true
        }
        if updatedSending {
            smsMutationEpoch &+= 1
            persistSms()
        }
        guard isBound, !isManualUnpair, let token = PeerConfigKeychain.loadBoundToken(), !token.isEmpty else {
            if connectionState != .wrongPasscode {
                connectionState = discoveredHostIp != nil ? .foundNeedsPasscode : .disconnected
            }
            return
        }

        connectionState = .reconnecting
        statusDetail = callState != .idle ? "Reconnecting live call..." : "Reconnecting to Actual phone..."
        reconnectAttempt += 1
        let backoffs: [Double] = [0.15, 0.45, 0.9, 1.5, 2.2]
        let delaySec = backoffs[min(max(0, reconnectAttempt - 1), backoffs.count - 1)]
        reconnectTask?.cancel()
        reconnectTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(delaySec * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if self.isBound && !self.isManualUnpair && !(self.connectionState == .connected && self.isSocketAlive) {
                    if self.reconnectAttempt >= 2 || Self.getLocalWiFiAddress() == nil {
                        self.attemptAutoJoinAndroidHotspot(reason: "reconnect attempt \(self.reconnectAttempt)")
                    }
                    // On first four retries, immediately re-try the last working IP before doing a full subnet scan
                    if self.reconnectAttempt <= 4 && !hostAddress.isEmpty {
                        self.connectWebSocket(address: hostAddress, pin: nil, token: token)
                    } else {
                        self.startDiscovery()
                    }
                }
            }
        }
    }

    private func triggerDialCooldown() {
        lastCallEndedAt = Date()
        isDialCooldown = true
        dialCooldownTask?.cancel()
        dialCooldownTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.isDialCooldown = false
            }
        }
    }

    func requestCall(_ rawNumber: String, preferredSimSlot: Int? = nil) {
        let cleaned = EmergencyGuard.sanitize(rawNumber)
        guard !cleaned.isEmpty else {
            errorBanner = "Enter a phone number to call."
            return
        }
        if EmergencyGuard.isUssdCode(cleaned) {
            runUssdCode(cleaned)
            return
        }
        if EmergencyGuard.isEmergencyNumber(cleaned) {
            errorBanner = "Emergency numbers (\(cleaned)) cannot be placed through relay. Use your iPhone emergency dialer directly."
            return
        }
        guard connectionState == .connected,
              isSocketAlive,
              let task = webSocketTask,
              task.state == .running else {
            errorBanner = "Not connected to your Actual phone."
            if isBound && !isManualUnpair && connectionState != .reconnecting && connectionState != .connecting {
                startDiscovery()
            }
            return
        }
        guard callState == .idle else {
            return
        }
        if askSimBeforeCall {
            let display = contactName(for: cleaned) ?? cleaned
            pendingCallSimPrompt = PendingCallPrompt(
                number: cleaned,
                displayName: display,
                suggestedSlot: preferredSimSlot ?? selectedSimSlot
            )
            return
        }
        placeCall(cleaned, simSlot: preferredSimSlot)
    }

    func placeCall(_ rawNumber: String, simSlot: Int? = nil) {
        let cleaned = EmergencyGuard.sanitize(rawNumber)
        guard !cleaned.isEmpty else {
            errorBanner = "Enter a phone number to call."
            return
        }
        if EmergencyGuard.isUssdCode(cleaned) {
            runUssdCode(cleaned)
            return
        }
        if EmergencyGuard.isEmergencyNumber(cleaned) {
            errorBanner = "Emergency numbers (\(cleaned)) cannot be placed through relay. Use your iPhone emergency dialer directly."
            return
        }
        guard connectionState == .connected,
              isSocketAlive,
              let task = webSocketTask,
              task.state == .running else {
            errorBanner = "Not connected to your Actual phone."
            if isBound && !isManualUnpair && connectionState != .reconnecting && connectionState != .connecting {
                startDiscovery()
            }
            return
        }
        guard callState == .idle else {
            return
        }
        if let simSlot {
            selectSimSlot(simSlot)
        }
        let targetSlot = simSlot ?? selectedSimSlot
        if pendingHangupOnReconnect {
            // Do not permanently lock dialing if a previous hangup ack was missed while already connected
            clearPendingHangup()
        }
        let now = Date()
        // Block accidental re-dial right after hanging up or duplicate double-taps
        if now.timeIntervalSince(lastCallEndedAt) < 1.5 || isDialCooldown {
            return
        }
        if cleaned == lastDialNumber && now.timeIntervalSince(lastDialAt) < 2.0 {
            return
        }
        lastDialNumber = cleaned
        lastDialAt = now

        let reqId = UUID().uuidString
        let targetHost = activeHostAddress ?? discoveredHostIp ?? ""
        errorBanner = nil

        // Optimistic instant response on a live Wi-Fi socket; rolls back immediately if send fails
        CallHaptics.dialStarted()
        activeNumber = cleaned
        activeRequestId = reqId
        callDirection = "out"
        callStartedAt = Date()
        callDurationSec = 0
        muted = false
        callKit.forceDefaultAudioMode = false
        callState = .dialing
        BackgroundKeepAlive.shared.pauseForCall()
        if callKitEnabled {
            callKit.reportOutgoingCallConnecting(
                handle: cleaned,
                displayName: contactName(for: cleaned) ?? cleaned
            )
        }
        startAudioBridgeIfNeeded(udpPort: ActorConstants.udpPort, forceRestart: false)
        // Re-verify engine right after CallKit finishes activating audio so early ringback is audible
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.callState == .dialing || self.callState == .active else { return }
            self.audioBridge?.ensureEngineRunning(speakerOn: self.speakerOn)
        }

        sendEnvelope(
            SignalingEnvelope(
                type: "DIAL",
                deviceId: deviceId,
                number: cleaned,
                simSlot: targetSlot,
                requestId: reqId
            )
        ) { [weak self] error in
            if let error {
                Task { @MainActor in
                    guard let self else { return }
                    if self.activeRequestId == reqId {
                        self.callKit.reportCallEnded(reason: .failed)
                        self.audioBridge?.stop()
                        self.audioBridge = nil
                        self.activeAudioBridgePort = nil
                        self.callState = .idle
                        self.activeRequestId = nil
                        self.activeNumber = ""
                    }
                    self.errorBanner = "Connection lost — call not started."
                    self.handleSocketClosed(hostAddress: targetHost, task: task)
                    _ = error
                }
            }
        }
    }

    private func startAudioBridgeIfNeeded(udpPort: UInt16, forceRestart: Bool) {
        if !forceRestart, audioBridge != nil, activeAudioBridgePort == udpPort {
            return
        }
        let targetIp = activeHostAddress ?? discoveredHostIp
        guard let token = activeSessionToken,
              let ip = targetIp,
              !ip.hasPrefix("ws://") && !ip.hasPrefix("wss://") else {
            return
        }
        audioBridge?.stop()
        activeAudioBridgePort = udpPort
        let bridge = IosUdpAudioBridge(
            hostIp: ip,
            port: udpPort,
            sessionToken: token,
            speakerOn: speakerOn,
            muted: muted,
            aecEnabled: aecEnabled,
            micBoostEnabled: micBoostEnabled,
            onFirstPacketReceived: { [weak self] in
                Task { @MainActor in
                    if self?.callState == .dialing {
                        self?.audioStatusNote = "Live ringback / carrier audio"
                    } else if self?.audioStatusNote == "Live ringback / carrier audio" || self?.audioStatusNote == "Connecting voice audio..." {
                        self?.audioStatusNote = nil
                    }
                }
            },
            onAudioWarning: { [weak self] warning in
                Task { @MainActor in
                    self?.audioStatusNote = warning
                }
            },
            onForceDefaultModeFallback: { [weak self] in
                Task { @MainActor in
                    self?.callKit.forceDefaultAudioMode = true
                }
            }
        )
        self.audioBridge = bridge
        ensureMicrophonePermission { [weak self, weak bridge] granted in
            guard let self, let bridge, self.audioBridge === bridge else { return }
            self.micPermissionDenied = !granted
            if !granted {
                self.audioStatusNote = "Allow Microphone in iPhone Settings to send voice."
            } else if self.audioStatusNote == "Allow Microphone in iPhone Settings to send voice." {
                self.audioStatusNote = nil
            }
            bridge.start()
        }
    }

    func runUssdCode(_ rawCode: String) {
        let code = EmergencyGuard.sanitize(rawCode)
        guard connectionState == .connected else {
            errorBanner = "Connect to your Actual phone to run \(code)."
            return
        }
        let reqId = UUID().uuidString
        activeUssdRequestId = reqId
        ussdSession = UssdSessionState(
            code: code,
            status: "running",
            message: "Running \(code) on SIM \(selectedSimSlot + 1)...",
            simSlot: selectedSimSlot,
            requestId: reqId,
            canReply: false,
            canCancel: true
        )
        ussdTimeoutTask?.cancel()
        ussdTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self,
                      self.activeUssdRequestId == reqId,
                      !self.cancelledUssdRequestIds.contains(reqId),
                      self.ussdSession?.status == "running" else { return }
                self.activeUssdRequestId = nil
                self.ussdSession = UssdSessionState(
                    code: code,
                    status: "error",
                    message: "No response from carrier after 45 seconds. You can safely close this.",
                    simSlot: self.selectedSimSlot,
                    requestId: reqId,
                    canReply: false,
                    canCancel: false
                )
            }
        }
        sendEnvelope(
            SignalingEnvelope(
                type: "USSD_REQUEST",
                deviceId: deviceId,
                simSlot: selectedSimSlot,
                requestId: reqId,
                ussdCode: code
            )
        )
    }

    func sendUssdReply(_ rawReply: String) {
        let reply = rawReply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty, let current = ussdSession, let reqId = current.requestId ?? activeUssdRequestId else { return }
        guard connectionState == .connected else {
            errorBanner = "Connect to your Actual phone to reply to \(current.code)."
            return
        }
        ussdSession = UssdSessionState(
            code: current.code,
            status: "running",
            message: "Sending \"\(reply)\"...",
            simSlot: current.simSlot,
            requestId: reqId,
            canReply: false,
            canCancel: true
        )
        ussdTimeoutTask?.cancel()
        ussdTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self,
                      self.activeUssdRequestId == reqId,
                      !self.cancelledUssdRequestIds.contains(reqId),
                      self.ussdSession?.status == "running" else { return }
                self.activeUssdRequestId = nil
                self.ussdSession = UssdSessionState(
                    code: current.code,
                    status: "error",
                    message: "No reply from carrier after 60 seconds.",
                    simSlot: current.simSlot,
                    requestId: reqId,
                    canReply: false,
                    canCancel: false
                )
            }
        }
        sendEnvelope(
            SignalingEnvelope(
                type: "USSD_REPLY",
                deviceId: deviceId,
                simSlot: current.simSlot,
                requestId: reqId,
                message: reply,
                ussdCode: current.code
            )
        )
    }

    func dismissUssdDialog() {
        let current = ussdSession
        let reqId = current?.requestId ?? activeUssdRequestId
        ussdTimeoutTask?.cancel()
        ussdTimeoutTask = nil
        if let reqId, !reqId.isEmpty {
            cancelledUssdRequestIds.insert(reqId)
            if current?.status == "running" || current?.status == "menu" || current?.canCancel == true {
                sendEnvelope(
                    SignalingEnvelope(
                        type: "USSD_CANCEL",
                        deviceId: deviceId,
                        requestId: reqId,
                        ussdCode: current?.code
                    )
                )
            }
        }
        activeUssdRequestId = nil
        ussdSession = nil
    }

    func silenceIncomingRinger(notifyPeer: Bool = true) {
        guard isIncomingRinging else { return }
        NotificationHelper.shared.stopRingtone()
        isRingerSilenced = true
        if notifyPeer {
            sendEnvelope(SignalingEnvelope(type: "SILENCE_RINGER", deviceId: deviceId, requestId: activeRequestId))
        }
    }

    func answerIncomingCall(fromCallKit: Bool = false) {
        guard callState != .active else { return }
        isRingerSilenced = false
        BackgroundKeepAlive.shared.pauseForCall()
        NotificationHelper.shared.stopRingtone()
        NotificationHelper.shared.clearIncomingCallNotification()
        callStartedAt = Date()
        callDurationSec = 0
        if !didBuzzForCall {
            didBuzzForCall = true
            CallHaptics.callConnected()
        }
        if !fromCallKit && callKit.hasActiveCall {
            callKit.reportCallConnectedFromRemote()
        }
        sendEnvelope(SignalingEnvelope(type: "ANSWER", deviceId: deviceId, requestId: activeRequestId))
        muted = false
        callKit.forceDefaultAudioMode = false
        callState = .active
        startAudioBridgeIfNeeded(udpPort: ActorConstants.udpPort, forceRestart: false)
        audioBridge?.ensureEngineRunning(speakerOn: speakerOn)
        audioBridge?.setMuted(false)
        startCallTimer(resetStartTime: false)
    }

    func rejectIncomingCall(fromCallKit: Bool = false) {
        guard callState != .idle else { return }
        isRingerSilenced = false
        let reqId = activeRequestId
        NotificationHelper.shared.stopRingtone()
        NotificationHelper.shared.clearIncomingCallNotification()
        NotificationHelper.shared.clearOngoingCallNotification()
        CallHaptics.callEnded()
        if !fromCallKit && callKit.hasActiveCall {
            callKit.requestEndCallFromApp()
        }
        sendReliableEndEnvelope(type: "REJECT", requestId: reqId, reason: "user_declined")
        if !activeNumber.isEmpty {
            recordRecent(number: activeNumber, simSlot: selectedSimSlot, duration: 0, callType: "rejected")
        }
        stopCallTimer()
        audioBridge?.stop()
        audioBridge = nil
        activeAudioBridgePort = nil
        muted = false
        speakerOn = false
        callKit.isSpeakerOn = false
        callDirection = "out"
        activeRequestId = nil
        activeNumber = ""
        callState = .idle
        callDurationSec = 0
        triggerDialCooldown()
        if isBound && keepAliveWhileLocked {
            BackgroundKeepAlive.shared.resumeAfterCall()
        }
        flushPendingPostCallSyncIfNeeded()
    }

    func hangupCall(bypassDebounce: Bool = false, fromCallKit: Bool = false) {
        guard callState != .idle else { return }
        let now = Date()
        // Only debounce rapid duplicate taps (never block cancelling a call right after dialing)
        if !bypassDebounce && now.timeIntervalSince(lastHangupAt) < 0.35 {
            return
        }
        lastHangupAt = now
        let reqId = activeRequestId

        NotificationHelper.shared.stopRingtone()
        NotificationHelper.shared.clearIncomingCallNotification()
        NotificationHelper.shared.clearOngoingCallNotification()
        CallHaptics.callEnded()
        if !fromCallKit && callKit.hasActiveCall {
            callKit.requestEndCallFromApp()
        }
        sendReliableEndEnvelope(type: "HANGUP", requestId: reqId, reason: "user_hangup")
        if !activeNumber.isEmpty {
            recordRecent(number: activeNumber, simSlot: selectedSimSlot, duration: callDurationSec, callType: callDirection == "in" ? "incoming" : "outgoing")
        }
        stopCallTimer()
        audioBridge?.stop()
        audioBridge = nil
        activeAudioBridgePort = nil
        muted = false
        speakerOn = false
        callKit.isSpeakerOn = false
        callDirection = "out"
        activeRequestId = nil
        activeNumber = ""
        callState = .idle
        callDurationSec = 0
        triggerDialCooldown()
        if isBound && keepAliveWhileLocked {
            BackgroundKeepAlive.shared.resumeAfterCall()
        }
        flushPendingPostCallSyncIfNeeded()
    }

    private func clearPendingHangup() {
        hangupRetryTask?.cancel()
        hangupRetryTask = nil
        hangupClearTask?.cancel()
        hangupClearTask = nil
        pendingHangupOnReconnect = false
        pendingHangupRequestId = nil
    }

    private func sendReliableEndEnvelope(type: String, requestId: String?, reason: String) {
        let env = SignalingEnvelope(type: type, deviceId: deviceId, requestId: requestId, reason: reason)
        if connectionState != .connected || webSocketTask == nil {
            pendingHangupOnReconnect = true
            pendingHangupRequestId = requestId
            if isBound && !isManualUnpair {
                startDiscovery()
            }
            return
        }
        pendingHangupOnReconnect = true
        pendingHangupRequestId = requestId
        sendEnvelope(env) { [weak self] error in
            if error != nil {
                Task { @MainActor in
                    self?.pendingHangupOnReconnect = true
                    self?.pendingHangupRequestId = requestId
                }
            }
        }
        hangupRetryTask?.cancel()
        hangupRetryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 850_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.pendingHangupOnReconnect else { return }
                if self.connectionState == .connected {
                    self.sendEnvelope(SignalingEnvelope(type: "HANGUP", deviceId: self.deviceId, requestId: requestId, reason: "hangup_retry"))
                }
            }
        }
        // Safety auto-clear so a dropped CALL_STATE: ENDED echo never permanently locks the Keypad
        hangupClearTask?.cancel()
        hangupClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.pendingHangupOnReconnect, self.connectionState == .connected, self.isSocketAlive else { return }
                self.clearPendingHangup()
            }
        }
    }

    func unpairPhones() {
        isManualUnpair = true
        mirrorActive = false
        mirrorFrame = nil
        BackgroundKeepAlive.shared.setEnabled(false)
        callKit.reportCallEnded(reason: .remoteEnded)
        reconnectTask?.cancel()
        autoSyncTask?.cancel()
        closeSocketOnly()
        defaults.set(false, forKey: Keys.isBound)
        defaults.removeObject(forKey: Keys.boundToken)
        PeerConfigKeychain.clearBoundToken()
        PeerConfigKeychain.clearPeerConfig()
        isBound = false
        activeSessionToken = nil
        errorBanner = nil
        syncControlWidgetSnapshot(forceReload: true)
        startDiscovery()
    }

    func sendEnvelope(_ envelope: SignalingEnvelope, completion: ((Error?) -> Void)? = nil) {
        guard let task = webSocketTask,
              let data = try? JSONEncoder().encode(envelope),
              let json = String(data: data, encoding: .utf8) else {
            completion?(NSError(domain: "SimpleCall", code: -1))
            return
        }
        let wireJson: String
        if let cipher = signalingCipher,
           envelope.type != "HELLO",
           envelope.type != "AUTH",
           envelope.type != "SIG_ENC" {
            guard let wrapped = cipher.encryptEnvelope(json),
                  let wrappedData = try? JSONEncoder().encode(wrapped),
                  let encoded = String(data: wrappedData, encoding: .utf8) else {
                completion?(NSError(domain: "SimpleCall", code: -2))
                return
            }
            wireJson = encoded
        } else {
            wireJson = json
        }
        task.send(.string(wireJson)) { error in
            completion?(error)
        }
    }

    private func startAutoSyncLoop() {
        autoSyncTask?.cancel()
        autoSyncTask = Task {
            // Android pushes SMS/call-log changes in real time; keep only a gentle 5-min safety sync
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 300_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if self.connectionState == .connected && self.isSocketAlive && self.callState == .idle {
                        self.lastFullSyncAt = Date()
                        self.sendDeltaSmsRequest()
                        self.sendDeltaCallLogRequest()
                    } else if self.callState != .idle {
                        self.pendingPostCallSync = true
                    }
                }
            }
        }
    }

    private func sendHeartbeatProbe() {
        guard isSocketAlive, let activeTask = webSocketTask, activeTask.state == .running else { return }
        activeTask.sendPing { [weak self] error in
            guard let self else { return }
            Task { @MainActor in
                guard self.webSocketTask === activeTask else { return }
                if error == nil {
                    self.lastServerResponseAt = Date()
                    self.consecutiveHeartbeatFailures = 0
                }
            }
        }
        sendEnvelope(
            SignalingEnvelope(
                type: "HEARTBEAT",
                deviceId: deviceId,
                seq: Int64(Date().timeIntervalSince1970),
                timestamp: Int64(Date().timeIntervalSince1970 * 1000)
            )
        ) { [weak self] error in
            guard let self else { return }
            Task { @MainActor in
                guard self.webSocketTask === activeTask else { return }
                if error != nil {
                    self.consecutiveHeartbeatFailures += 1
                    if self.consecutiveHeartbeatFailures >= 8 && Date().timeIntervalSince(self.lastServerResponseAt) > 45.0 {
                        self.handleSocketClosed(hostAddress: self.activeHostAddress ?? "", task: activeTask)
                    }
                } else {
                    self.consecutiveHeartbeatFailures = 0
                }
            }
        }
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task {
            var seq: Int64 = 1
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.applySharedControlStateIfNewer()
                    guard self.isSocketAlive, let activeTask = self.webSocketTask else { return }
                    self.consumePendingWidgetControlCommands()
                    if Date().timeIntervalSince(self.lastServerResponseAt) > 38.0 {
                        self.handleSocketClosed(hostAddress: self.activeHostAddress ?? "", task: activeTask)
                        return
                    }
                    // Native RFC 6455 ping keeps Wi-Fi/Hotspot TCP alive at OS level
                    activeTask.sendPing { [weak self] error in
                        guard let self else { return }
                        Task { @MainActor in
                            guard self.webSocketTask === activeTask else { return }
                            if error == nil {
                                self.lastServerResponseAt = Date()
                                self.consecutiveHeartbeatFailures = 0
                            }
                        }
                    }
                    self.sendEnvelope(
                        SignalingEnvelope(
                            type: "HEARTBEAT",
                            deviceId: self.deviceId,
                            seq: seq,
                            timestamp: Int64(Date().timeIntervalSince1970 * 1000)
                        )
                    ) { [weak self] error in
                        guard let self else { return }
                        Task { @MainActor in
                            guard self.webSocketTask === activeTask else { return }
                            if error != nil {
                                self.consecutiveHeartbeatFailures += 1
                                if self.consecutiveHeartbeatFailures >= 5 && Date().timeIntervalSince(self.lastServerResponseAt) > 25.0 {
                                    self.handleSocketClosed(hostAddress: self.activeHostAddress ?? "", task: activeTask)
                                }
                            } else {
                                self.consecutiveHeartbeatFailures = 0
                            }
                        }
                    }
                }
                seq += 1
            }
        }
    }

    private func startCallTimer(resetStartTime: Bool = true) {
        durationTask?.cancel()
        if resetStartTime || callStartedAt == Date.distantPast {
            callStartedAt = Date()
        }
        let anchor = callStartedAt
        callDurationSec = max(0, Int(Date().timeIntervalSince(anchor)))
        durationTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard !Task.isCancelled else { return }
                let elapsed = max(0, Int(Date().timeIntervalSince(anchor)))
                await MainActor.run {
                    guard let self else { return }
                    if self.callDurationSec != elapsed {
                        self.callDurationSec = elapsed
                    }
                    if self.audioStatusNote == "Connecting voice audio..." && self.audioBridge?.isReceivingPackets == true {
                        self.audioStatusNote = nil
                    }
                }
            }
        }
    }

    private func stopCallTimer() {
        durationTask?.cancel()
        durationTask = nil
    }

    private func closeSocketOnly() {
        isSocketAlive = false
        signalingCipher = nil
        pendingAuth = nil
        connectWatchdogTask?.cancel()
        connectWatchdogTask = nil
        heartbeatTask?.cancel()
        autoSyncTask?.cancel()
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
    }

    private func recordRecent(number: String, simSlot: Int, duration: Int, callType: String = "outgoing") {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let entry = RecentCallEntry(
            id: UUID().uuidString,
            number: number,
            simSlot: simSlot,
            durationSec: duration,
            timestamp: formatter.string(from: Date()),
            callType: callType,
            timestampMs: nowMs
        )
        recents = [entry] + recents.prefix(499)
        if let encoded = try? JSONEncoder().encode(recents) {
            defaults.set(encoded, forKey: Keys.recents)
        }
    }

    nonisolated static func phoneMatchKey(_ raw: String) -> String {
        let digits = raw.filter(\.isNumber)
        return digits.count > 10 ? String(digits.suffix(10)) : digits
    }

    nonisolated static func threadMatchKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(where: { $0.isLetter }) {
            return trimmed.lowercased()
        }
        let key = phoneMatchKey(trimmed)
        return key.isEmpty ? trimmed.lowercased() : key
    }

    nonisolated private static func cleanHostString(_ raw: String) -> String {
        raw.split(separator: "%").first.map(String.init) ?? raw
    }

    nonisolated private static func tcpProbe(ip: String, port: UInt16, timeoutMs: Int) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
        return await withCheckedContinuation { continuation in
            let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(ip), port: nwPort)
            let conn = NWConnection(to: endpoint, using: .tcp)
            final class Gate: @unchecked Sendable {
                private let lock = NSLock()
                private var done = false
                func claim() -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    if done { return false }
                    done = true
                    return true
                }
            }
            let gate = Gate()

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if gate.claim() {
                        conn.cancel()
                        continuation.resume(returning: true)
                    }
                case .failed, .cancelled:
                    if gate.claim() {
                        continuation.resume(returning: false)
                    }
                default:
                    break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) {
                if gate.claim() {
                    conn.cancel()
                    continuation.resume(returning: false)
                }
            }
        }
    }

    nonisolated static func getLocalWiFiAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr {
            defer { freeifaddrs(ifaddr) }
            for ptr in sequence(first: firstAddr, next: { $0.pointee.ifa_next }) {
                let interface = ptr.pointee
                let addrFamily = interface.ifa_addr.pointee.sa_family
                if addrFamily == UInt8(AF_INET) {
                    let name = String(cString: interface.ifa_name)
                    if name == "en0" {
                        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        let hostnameLen = socklen_t(hostname.count)
                        getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len), &hostname, hostnameLen, nil, 0, NI_NUMERICHOST)
                        address = String(cString: hostname)
                        break
                    }
                }
            }
        }
        return address
    }
}
