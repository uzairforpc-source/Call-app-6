import Foundation
import UIKit
import NetworkExtension

@MainActor
extension ActorClient {
    func sendDeviceControl(action: String, value: String? = nil, queueIfDisconnected: Bool = false) {
        guard connectionState == .connected && isSocketAlive else {
            if queueIfDisconnected {
                SharedWidgetStore.enqueueControlCommand(action: action, value: value)
                applySharedControlStateIfNewer()
            } else {
                remoteDeviceState.lastStatusMessage = "Not connected to Android phone."
                remoteDeviceState.lastStatusOk = false
            }
            return
        }
        let key = action.lowercased()
        let reqId = UUID().uuidString
        let lockDuration: TimeInterval = (key == "data_sim" || key == "hotspot" || key == "airplane_mode") ? 5.0 : 3.5
        pendingControlOverrides[key] = (reqId: reqId, expiresAt: Date().addingTimeInterval(lockDuration))

        // Optimistic immediate UI & widget update (protected against stale polls until Android confirms reqId)
        let boolVal = (value ?? "").lowercased() == "true"
        switch key {
        case "mobile_data": remoteDeviceState.mobileDataEnabled = boolVal
        case "data_sim": remoteDeviceState.dataSimSlot = Int(value ?? "0") ?? remoteDeviceState.dataSimSlot
        case "hotspot": remoteDeviceState.hotspotEnabled = boolVal
        case "wifi": remoteDeviceState.wifiEnabled = boolVal
        case "bluetooth": remoteDeviceState.bluetoothEnabled = boolVal
        case "airplane_mode": remoteDeviceState.airplaneModeEnabled = boolVal
        case "flashlight": remoteDeviceState.flashlightEnabled = boolVal
        case "ringer_mode": remoteDeviceState.ringerMode = (value ?? "normal").lowercased()
        case "screen_wake": remoteDeviceState.screenOn = true
        case "screen_lock": remoteDeviceState.screenOn = false
        default: break
        }
        remoteDeviceState.lastStatusOk = true
        deviceControlBusy = false
        syncControlWidgetSnapshot()
        sendEnvelope(
            SignalingEnvelope(
                type: "DEVICE_CONTROL",
                deviceId: deviceId,
                requestId: reqId,
                controlAction: action,
                controlValue: value
            )
        )
    }

    func setDeviceVolume(stream: String, level: Int) {
        let key = stream.lowercased()
        let clamped: Int
        switch key {
        case "ring":
            clamped = max(0, min(max(1, remoteDeviceState.ringMaxVolume), level))
            remoteDeviceState.ringVolume = clamped
        case "media":
            clamped = max(0, min(max(1, remoteDeviceState.mediaMaxVolume), level))
            remoteDeviceState.mediaVolume = clamped
        case "alarm":
            clamped = max(0, min(max(1, remoteDeviceState.alarmMaxVolume), level))
            remoteDeviceState.alarmVolume = clamped
        case "call":
            clamped = max(1, min(max(1, remoteDeviceState.callMaxVolume), level))
            remoteDeviceState.callVolume = clamped
        default:
            return
        }
        guard connectionState == .connected && isSocketAlive else { return }
        let reqId = UUID().uuidString
        pendingControlOverrides["volume_\(key)"] = (reqId: reqId, expiresAt: Date().addingTimeInterval(3.5))
        sendEnvelope(
            SignalingEnvelope(
                type: "DEVICE_CONTROL",
                deviceId: deviceId,
                requestId: reqId,
                controlAction: "set_volume",
                controlValue: "\(key):\(clamped)"
            )
        )
    }

    func scanAndroidWifi() {
        guard connectionState == .connected && isSocketAlive else {
            remoteDeviceState.wifiScanning = false
            return
        }
        remoteDeviceState.wifiScanning = true
        sendEnvelope(
            SignalingEnvelope(
                type: "WIFI_SCAN",
                deviceId: deviceId,
                requestId: UUID().uuidString
            )
        )
    }

    func connectAndroidWifi(ssid: String, password: String?, securityType: String = "wpa2") {
        let cleanSsid = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSsid.isEmpty, connectionState == .connected && isSocketAlive else { return }
        remoteDeviceState.wifiScanning = true
        remoteDeviceState.lastStatusMessage = "Connecting Android Wi-Fi to \(cleanSsid)..."
        remoteDeviceState.lastStatusOk = true
        sendEnvelope(
            SignalingEnvelope(
                type: "WIFI_CONNECT",
                deviceId: deviceId,
                requestId: UUID().uuidString,
                controlValue: securityType,
                wifiSsid: cleanSsid,
                wifiPassword: password
            )
        )
    }

    func disconnectAndroidWifi() {
        guard connectionState == .connected && isSocketAlive else { return }
        remoteDeviceState.wifiScanning = true
        remoteDeviceState.lastStatusMessage = "Disconnecting Android Wi-Fi..."
        remoteDeviceState.lastStatusOk = true
        sendEnvelope(
            SignalingEnvelope(
                type: "WIFI_DISCONNECT",
                deviceId: deviceId,
                requestId: UUID().uuidString
            )
        )
    }

    func setHotspotBandPreference(_ band: String) {
        _ = band
        guard connectionState == .connected && isSocketAlive else { return }
        remoteDeviceState.hotspotBand = "2.4ghz"
        syncControlWidgetSnapshot()
        sendEnvelope(
            SignalingEnvelope(
                type: "HOTSPOT_BAND",
                deviceId: deviceId,
                requestId: UUID().uuidString,
                controlValue: "2.4",
                hotspotBand: "2.4"
            )
        )
    }

    func updateAndroidHotspotCredentials(ssid: String, password: String) {
        let cleanSsid = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPass = password.trimmingCharacters(in: .whitespacesAndNewlines)
        androidHotspotSsid = cleanSsid
        androidHotspotPassword = cleanPass
        remoteDeviceState.hotspotSsid = cleanSsid
        remoteDeviceState.hotspotPassword = cleanPass
        defaults.set(cleanSsid, forKey: Keys.androidHotspotSsid)
        defaults.set(cleanPass, forKey: Keys.androidHotspotPassword)
    }

    func setAutoJoinHotspotEnabled(_ enabled: Bool) {
        autoJoinHotspotEnabled = enabled
        defaults.set(enabled, forKey: Keys.autoJoinHotspot)
    }

    func attemptAutoJoinAndroidHotspot(reason: String, force: Bool = false) {
        #if canImport(NetworkExtension)
        guard autoJoinHotspotEnabled, isBound, !isManualUnpair else { return }
        if connectionState == .connected && isSocketAlive && !force { return }
        let ssid = androidHotspotSsid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ssid.isEmpty else { return }

        if UIApplication.shared.applicationState != .active {
            pendingHotspotJoinWhenActive = true
            return
        }
        pendingHotspotJoinWhenActive = false

        let now = Date()
        if !force && (isJoiningHotspot || now.timeIntervalSince(lastHotspotJoinAttemptAt) < 18.0) {
            return
        }
        isJoiningHotspot = true
        lastHotspotJoinAttemptAt = now
        statusDetail = "Connecting to Android Hotspot (\(ssid))..."

        let pass = androidHotspotPassword
        let config: NEHotspotConfiguration
        if pass.count >= 8 {
            config = NEHotspotConfiguration(ssid: ssid, passphrase: pass, isWEP: false)
        } else {
            config = NEHotspotConfiguration(ssid: ssid)
        }
        config.joinOnce = false

        NEHotspotConfigurationManager.shared.apply(config) { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                self.isJoiningHotspot = false
                if let error = error as NSError? {
                    // Code 13 = alreadyAssociated, treat as success!
                    if error.domain == NEHotspotConfigurationErrorDomain && error.code == NEHotspotConfigurationError.alreadyAssociated.rawValue {
                        self.statusDetail = "Connected to Hotspot (\(ssid)) — finding Android..."
                        self.probeHotspotGatewayAddresses()
                    } else if error.domain == NEHotspotConfigurationErrorDomain && error.code == NEHotspotConfigurationError.userDenied.rawValue {
                        self.statusDetail = "Tap Connect Hotspot to join \(ssid)."
                    } else {
                        self.startDiscovery()
                    }
                    return
                }
                self.statusDetail = "Joined Hotspot (\(ssid)) — connecting..."
                self.probeHotspotGatewayAddresses()
            }
        }
        #endif
    }

    static func localSubnetGatewayCandidate() -> String? {
        guard let localIp = Self.getLocalWiFiAddress() else { return nil }
        let parts = localIp.split(separator: ".")
        guard parts.count == 4 else { return nil }
        let gw = "\(parts[0]).\(parts[1]).\(parts[2]).1"
        return gw == localIp ? nil : gw
    }

    private func probeHotspotGatewayAddresses() {
        guard let token = PeerConfigKeychain.loadBoundToken(), !token.isEmpty else {
            startDiscovery()
            return
        }
        var candidates: [String] = []
        if let detectedGw = Self.localSubnetGatewayCandidate(), Self.isAllowedHotspotHost(detectedGw) {
            candidates.append(detectedGw)
        }
        candidates.append(contentsOf: knownHostAddresses.filter { Self.isAllowedHotspotHost($0) })
        if let saved = defaults.string(forKey: Keys.boundHostIp), Self.isAllowedHotspotHost(saved) {
            candidates.append(saved)
        }
        candidates.append(contentsOf: ["192.168.43.1", "192.168.49.1", "192.168.137.1", "192.168.225.1"])
        let unique = Array(NSOrderedSet(array: candidates).compactMap { $0 as? String })
        for (idx, ip) in unique.enumerated() {
            Task { @MainActor [weak self] in
                if idx > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(idx * 180_000_000))
                }
                guard let self, self.isBound, !self.isManualUnpair, !(self.connectionState == .connected && self.isSocketAlive) else { return }
                self.connectWebSocket(address: ip, pin: nil, token: token)
            }
        }
        if connectionState != .connecting {
            startDiscovery()
        }
    }

    func syncAllNow() {
        guard connectionState == .connected else {
            remoteDeviceState.lastStatusMessage = "Connect to your Android phone first to sync."
            return
        }
        importFromActualPhone()
        syncMessages()
        syncCallLog()
        requestDeviceState()
        remoteDeviceState.lastStatusMessage = "Syncing contacts, messages, call log & device status..."
    }

}
