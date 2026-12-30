import Foundation
import UIKit
import Network
import CryptoKit

@MainActor
extension ActorClient {
    // MARK: - Audio Chip Diagnostics Fetch & Combined Export

    func requestAudioChipDiagnostics(captureTag: String = "auto") {
        guard connectionState == .connected && isSocketAlive else {
            audioChipError = true
            audioChipStatusMessage = "Connect to your Android phone first."
            return
        }
        let reqId = UUID().uuidString
        audioChipActiveRequestId = reqId
        audioChipChunkBuffer.removeAll()
        audioChipFetching = true
        audioChipFetchProgress = 0.05
        audioChipError = false
        audioChipStatusMessage = captureTag == "in_call"
            ? "Scanning live during-call audio chip & SmartPA state..."
            : "Inspecting audio chip, SmartPA, mixers, XMLs & HAL..."

        audioChipTimeoutTask?.cancel()
        audioChipTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 35_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.audioChipFetching, self.audioChipActiveRequestId == reqId else { return }
                self.audioChipFetching = false
                self.audioChipActiveRequestId = nil
                self.audioChipChunkBuffer.removeAll()
                self.audioChipError = true
                self.audioChipStatusMessage = "Timed out waiting for Android diagnostics. Make sure your Android app is updated and connected, then retry."
            }
        }

        sendEnvelope(
            SignalingEnvelope(
                type: "REQUEST_AUDIO_CHIP_DIAGNOSTICS",
                deviceId: deviceId,
                requestId: reqId,
                captureTag: captureTag
            )
        )
    }

    func resetAudioChipDiagnostics() {
        audioChipTimeoutTask?.cancel()
        audioChipActiveRequestId = nil
        audioChipChunkBuffer.removeAll()
        audioChipFetching = false
        audioChipFetchProgress = 0
        audioChipIdleSnapshot = nil
        audioChipInCallSnapshot = nil
        audioChipPromptDuringCall = false
        audioChipError = false
        audioChipStatusMessage = nil
    }

    func buildAudioChipReportDocument() -> PlainTextDocument {
        let combined = AudioChipReportBuilder.buildCombinedReport(
            idle: audioChipIdleSnapshot,
            inCall: audioChipInCallSnapshot
        )
        return PlainTextDocument(text: combined)
    }

    func suggestedAudioChipReportFilename() -> String {
        AudioChipReportBuilder.suggestedFilename(
            idle: audioChipIdleSnapshot,
            inCall: audioChipInCallSnapshot
        )
    }

    func handleAudioChipDiagnosticsChunk(_ env: SignalingEnvelope) {
        guard let reqId = env.requestId, reqId == audioChipActiveRequestId else { return }
        if env.success == false {
            audioChipTimeoutTask?.cancel()
            audioChipFetching = false
            audioChipActiveRequestId = nil
            audioChipChunkBuffer.removeAll()
            audioChipError = true
            audioChipStatusMessage = env.message ?? "Android could not collect audio chip diagnostics."
            return
        }

        let idx = env.diagChunkIndex ?? 0
        let total = max(1, env.diagTotalChunks ?? 1)
        let piece = env.diagChunkData ?? ""
        audioChipChunkBuffer[idx] = piece
        audioChipFetchProgress = min(0.99, Double(audioChipChunkBuffer.count) / Double(total))
        if let msg = env.message, !msg.isEmpty {
            audioChipStatusMessage = msg
        }

        guard audioChipChunkBuffer.count >= total else { return }

        audioChipTimeoutTask?.cancel()
        var merged = ""
        for i in 0..<total {
            merged.append(audioChipChunkBuffer[i] ?? "")
        }
        audioChipChunkBuffer.removeAll()
        audioChipActiveRequestId = nil
        audioChipFetching = false
        audioChipFetchProgress = 1.0
        audioChipError = false

        let inCall = env.diagInCall ?? false
        let tag = env.captureTag ?? (inCall ? "in_call" : "idle")
        let byteCount = env.diagTotalBytes ?? merged.utf8.count
        let snap = AudioChipSnapshot(
            captureTag: tag,
            inCall: inCall,
            callState: env.diagCallState ?? (inCall ? "ACTIVE" : "IDLE"),
            model: env.diagModel ?? peerDeviceName,
            totalBytes: byteCount,
            mutedSpeakerCount: env.diagMutedSpeakerCount ?? 0,
            mutedMicCount: env.diagMutedMicCount ?? 0,
            capturedAt: Date(),
            reportText: merged
        )

        if inCall {
            audioChipInCallSnapshot = snap
            audioChipPromptDuringCall = false
            let kb = String(format: "%.1f KB", Double(byteCount) / 1024.0)
            audioChipStatusMessage = audioChipIdleSnapshot != nil
                ? "During-call snapshot captured (\(kb)) with Idle diff ready. Tap Save Report to Files (.txt)."
                : "Live during-call snapshot captured (\(kb)). Tap Save Report to Files (.txt)."
        } else {
            audioChipIdleSnapshot = snap
            audioChipPromptDuringCall = (audioChipInCallSnapshot == nil)
            let kb = String(format: "%.1f KB", Double(byteCount) / 1024.0)
            if tag == "in_call_requested_while_idle" {
                audioChipStatusMessage = "Saved baseline (\(kb)), but Android reported no active call. Start a call and tap Capture During-Call Snapshot."
            } else {
                audioChipStatusMessage = "Baseline (Idle) captured (\(kb)). Save now or make a brief test call to capture active routing too."
            }
        }
    }

    // MARK: - Wi-Fi / Hotspot / DBS Tech Compatibility Report Fetch & Export

    func requestWifiTechDiagnostics() {
        guard connectionState == .connected && isSocketAlive else {
            wifiTechError = true
            wifiTechStatusMessage = "Connect to your Android phone first."
            return
        }
        let reqId = UUID().uuidString
        wifiTechActiveRequestId = reqId
        wifiTechChunkBuffer.removeAll()
        wifiTechFetching = true
        wifiTechFetchProgress = 0.08
        wifiTechError = false
        wifiTechStatusMessage = "Inspecting Wi-Fi chip, iw list, DBS concurrency, SoftAP & NAT..."

        wifiTechTimeoutTask?.cancel()
        wifiTechTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 35_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.wifiTechFetching, self.wifiTechActiveRequestId == reqId else { return }
                self.wifiTechFetching = false
                self.wifiTechActiveRequestId = nil
                self.wifiTechChunkBuffer.removeAll()
                self.wifiTechError = true
                self.wifiTechStatusMessage = "Timed out waiting for Android Wi-Fi tech report. Make sure the Android app is updated and connected."
            }
        }

        sendEnvelope(
            SignalingEnvelope(
                type: "REQUEST_WIFI_TECH_DIAGNOSTICS",
                deviceId: deviceId,
                requestId: reqId,
                captureTag: "wifi_tech"
            )
        )
    }

    func resetWifiTechDiagnostics() {
        wifiTechTimeoutTask?.cancel()
        wifiTechActiveRequestId = nil
        wifiTechChunkBuffer.removeAll()
        wifiTechFetching = false
        wifiTechFetchProgress = 0
        wifiTechReportText = nil
        wifiTechReportBytes = 0
        wifiTechReportModel = ""
        wifiTechStatusMessage = nil
        wifiTechError = false
    }

    func buildWifiTechReportDocument() -> PlainTextDocument {
        PlainTextDocument(text: wifiTechReportText ?? "")
    }

    func suggestedWifiTechReportFilename() -> String {
        let rawModel = (wifiTechReportModel.isEmpty ? peerDeviceName : wifiTechReportModel)
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let safeModel = rawModel.isEmpty ? "Android" : rawModel
        return "SimpleCall-WiFi-Tech-\(safeModel).txt"
    }

    func handleWifiTechDiagnosticsChunk(_ env: SignalingEnvelope) {
        guard let reqId = env.requestId, reqId == wifiTechActiveRequestId else { return }
        if env.success == false {
            wifiTechTimeoutTask?.cancel()
            wifiTechFetching = false
            wifiTechActiveRequestId = nil
            wifiTechChunkBuffer.removeAll()
            wifiTechError = true
            wifiTechStatusMessage = env.message ?? "Android could not collect Wi-Fi tech report."
            return
        }

        let idx = env.diagChunkIndex ?? 0
        let total = max(1, env.diagTotalChunks ?? 1)
        wifiTechChunkBuffer[idx] = env.diagChunkData ?? ""
        wifiTechFetchProgress = min(0.99, Double(wifiTechChunkBuffer.count) / Double(total))
        if let msg = env.message, !msg.isEmpty {
            wifiTechStatusMessage = msg
        }

        guard wifiTechChunkBuffer.count >= total else { return }

        wifiTechTimeoutTask?.cancel()
        var merged = ""
        for i in 0..<total {
            merged.append(wifiTechChunkBuffer[i] ?? "")
        }
        wifiTechChunkBuffer.removeAll()
        wifiTechActiveRequestId = nil
        wifiTechFetching = false
        wifiTechFetchProgress = 1.0
        wifiTechError = false
        wifiTechReportText = merged
        wifiTechReportBytes = env.diagTotalBytes ?? merged.utf8.count
        wifiTechReportModel = env.diagModel ?? peerDeviceName
        let kb = String(format: "%.1f KB", Double(wifiTechReportBytes) / 1024.0)
        wifiTechStatusMessage = "Ready! Captured \(kb) — tap Save Wi-Fi Report (.txt)."
    }


    // MARK: - Live Android Screen Mirror & Remote Control

    func startScreenMirror(quality: String? = nil) {
        let q = quality ?? "ultra"
        mirrorQuality = q
        guard connectionState == .connected else {
            mirrorStatusMessage = "Connect to your Android phone first."
            return
        }
        mirrorSeqLock.lock()
        mirrorLatestIncomingSeq = 0
        mirrorSeqLock.unlock()
        mirrorTcpBuffer.resetH264Meta()
        mirrorHighestDecodedSeq = 0
        mirrorFrameTimestamps.removeAll()
        mirrorFps = 0
        mirrorFrame = nil
        mirrorUsingH264 = false
        H264MirrorDecoder.shared.reset()
        mirrorStatusMessage = "Starting 60 FPS Android screen stream..."
        mirrorActive = true
        sendEnvelope(
            SignalingEnvelope(
                type: "SCREEN_MIRROR_START",
                deviceId: deviceId,
                requestId: UUID().uuidString,
                screenQuality: q
            )
        )
        connectMirrorTcp(port: mirrorPort)
    }

    func stopScreenMirror() {
        let wasActive = mirrorActive
        mirrorActive = false
        mirrorUsingH264 = false
        mirrorFps = 0
        mirrorFrameTimestamps.removeAll()
        mirrorStatusMessage = nil
        mirrorSeqLock.lock()
        mirrorLatestIncomingSeq = 0
        mirrorSeqLock.unlock()
        mirrorTcpBuffer.resetH264Meta()
        _ = sendFastMirrorTcpLine("CANCEL 0.5 0.5")
        disconnectMirrorTcp()
        H264MirrorDecoder.shared.reset()
        guard wasActive, connectionState == .connected else { return }
        sendEnvelope(
            SignalingEnvelope(
                type: "SCREEN_MIRROR_STOP",
                deviceId: deviceId,
                requestId: UUID().uuidString
            )
        )
    }

    func connectMirrorTcp(port: UInt16) {
        disconnectMirrorTcp()
        guard mirrorActive else { return }
        let host = (discoveredHostIp?.isEmpty == false ? discoveredHostIp : defaults.string(forKey: Keys.boundHostIp)) ?? ""
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let authToken = activeSessionToken ?? PeerConfigKeychain.loadBoundToken() ?? ""

        let tcpOpts = NWProtocolTCP.Options()
        tcpOpts.noDelay = true
        tcpOpts.enableFastOpen = true
        let params = NWParameters(tls: nil, tcp: tcpOpts)
        params.serviceClass = .interactiveVideo
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        mirrorTcpConn = conn
        mirrorTcpConnected = false
        let buffer = mirrorTcpBuffer
        buffer.clear(keepingCapacity: true)

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let authData = Data((authToken + "\n").utf8)
                conn.send(content: authData, completion: .contentProcessed { _ in })
                Task { @MainActor [weak self] in
                    self?.mirrorTcpConnected = true
                }
                self.receiveMirrorTcpLoop(conn: conn, buffer: buffer)
            case .failed, .cancelled:
                Task { @MainActor [weak self] in
                    if self?.mirrorTcpConn === conn {
                        self?.mirrorTcpConnected = false
                    }
                }
            default:
                break
            }
        }
        conn.start(queue: mirrorTcpQueue)
    }

    private func disconnectMirrorTcp() {
        mirrorTcpConnected = false
        mirrorTcpConn?.cancel()
        mirrorTcpConn = nil
        mirrorTcpBuffer.clear(keepingCapacity: false)
    }

    private nonisolated func receiveMirrorTcpLoop(conn: NWConnection, buffer: MirrorTcpFrameBuffer) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 131072) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let (packets, invalid) = buffer.appendAndDrain(data)
                if invalid {
                    conn.cancel()
                    return
                }
                if !packets.isEmpty {
                    var jpegFallbackPackets: [Data] = []
                    for packet in packets {
                        // Fast path: decode TS v2 H.264 Annex-B right off mirrorTcpQueue with ZERO MainActor hop!
                        if packet.count > 12 && packet[0] == 0x54 && packet[1] == 0x53 && packet[2] == 0x02 {
                            let isKey = (packet[3] & 0x01) != 0
                            let w = (Int(packet[4]) << 8) | Int(packet[5])
                            let h = (Int(packet[6]) << 8) | Int(packet[7])
                            let payload = packet.subdata(in: 12..<packet.count)
                            H264MirrorDecoder.shared.enqueueAnnexBFrame(payload, isKeyframe: isKey)

                            let notifyUI = buffer.shouldNotifyH264Meta(width: w, height: h)

                            if notifyUI {
                                Task { @MainActor [weak self] in
                                    guard let self, self.mirrorActive else { return }
                                    if !self.mirrorUsingH264 {
                                        self.mirrorUsingH264 = true
                                    }
                                    if w > 0 && h > 0 && (Int(self.mirrorResolution.width) != w || Int(self.mirrorResolution.height) != h) {
                                        self.mirrorResolution = CGSize(width: w, height: h)
                                    }
                                }
                            }
                        } else {
                            jpegFallbackPackets.append(packet)
                        }
                    }
                    if !jpegFallbackPackets.isEmpty {
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            for packet in jpegFallbackPackets {
                                self.handleIncomingBinary(packet)
                            }
                        }
                    }
                }
            }
            if isComplete || error != nil {
                Task { @MainActor [weak self] in
                    if self?.mirrorTcpConn === conn {
                        self?.mirrorTcpConnected = false
                    }
                }
                return
            }
            self.receiveMirrorTcpLoop(conn: conn, buffer: buffer)
        }
    }

    private func sendFastMirrorTcpLine(_ line: String) -> Bool {
        guard mirrorTcpConnected, let conn = mirrorTcpConn else { return false }
        let payload = Data((line + "\n").utf8)
        conn.send(content: payload, completion: .contentProcessed { _ in })
        return true
    }

    func setScreenMirrorQuality(_ quality: String) {
        mirrorQuality = quality
        guard connectionState == .connected, mirrorActive else { return }
        sendEnvelope(
            SignalingEnvelope(
                type: "SCREEN_MIRROR_QUALITY",
                deviceId: deviceId,
                requestId: UUID().uuidString,
                screenQuality: quality
            )
        )
    }

    /// Ultra-low-latency live touch event streaming directly over TCP_NODELAY (<3 ms).
    func sendLiveTouch(phase: String, point: CGPoint) {
        guard connectionState == .connected else { return }
        let cx = max(0.0, min(1.0, Double(point.x)))
        let cy = max(0.0, min(1.0, Double(point.y)))
        let cmd: String
        switch phase.lowercased() {
        case "down":
            cmd = "DOWN \(cx) \(cy)"
        case "move":
            cmd = "MOVE \(cx) \(cy)"
        case "up":
            cmd = "UP \(cx) \(cy)"
        default:
            cmd = "CANCEL \(cx) \(cy)"
        }
        if sendFastMirrorTcpLine(cmd) { return }
        // Only fall back to WebSocket on final up/tap if TCP isn't attached yet
        if phase.lowercased() == "up" {
            sendEnvelope(
                SignalingEnvelope(
                    type: "SCREEN_TOUCH",
                    deviceId: deviceId,
                    touchAction: "tap",
                    touchX: cx,
                    touchY: cy
                )
            )
        }
    }

    func sendScreenTouch(
        action: String,
        start: CGPoint,
        end: CGPoint? = nil,
        durationMs: Int? = nil
    ) {
        guard connectionState == .connected else { return }
        let cx = max(0.0, min(1.0, Double(start.x)))
        let cy = max(0.0, min(1.0, Double(start.y)))
        let ex = end.map { max(0.0, min(1.0, Double($0.x))) }
        let ey = end.map { max(0.0, min(1.0, Double($0.y))) }

        // Fast path: straight over TCP_NODELAY mirror socket (<3ms!)
        let sentFast: Bool
        switch action.lowercased() {
        case "swipe":
            sentFast = sendFastMirrorTcpLine("SWIPE \(cx) \(cy) \(ex ?? cx) \(ey ?? cy) \(durationMs ?? 180)")
        case "long_press":
            sentFast = sendFastMirrorTcpLine("LONG \(cx) \(cy) \(durationMs ?? 550)")
        default:
            sentFast = sendFastMirrorTcpLine("TAP \(cx) \(cy)")
        }
        if sentFast { return }

        sendEnvelope(
            SignalingEnvelope(
                type: "SCREEN_TOUCH",
                deviceId: deviceId,
                touchAction: action,
                touchX: cx,
                touchY: cy,
                touchEndX: ex,
                touchEndY: ey,
                touchDurationMs: durationMs
            )
        )
    }

    func sendScreenKey(_ keyAction: String) {
        guard connectionState == .connected else { return }
        CallHaptics.controlTap()
        if sendFastMirrorTcpLine("KEY \(keyAction)") { return }
        sendEnvelope(
            SignalingEnvelope(
                type: "SCREEN_KEY",
                deviceId: deviceId,
                keyAction: keyAction
            )
        )
    }

    func sendScreenText(_ text: String) {
        guard connectionState == .connected, !text.isEmpty else { return }
        sendEnvelope(
            SignalingEnvelope(
                type: "SCREEN_TEXT",
                deviceId: deviceId,
                inputText: text
            )
        )
    }

    // MARK: - Remote Android APK Update (.apk or GitHub Actions .zip)

    func uploadAndroidApkUpdate(from url: URL) {
        guard connectionState == .connected, isSocketAlive, let wsTask = webSocketTask else {
            apkUpdateError = true
            apkUpdateStatus = "Connect to your Android phone first before sending an update."
            return
        }
        apkUploadTask?.cancel()
        stagedApkUpdate = nil
        apkUpdateError = false
        apkUploadInProgress = true
        apkUploadProgress = 0
        apkUpdateStatus = "Reading selected file..."

        let reqId = UUID().uuidString
        apkUploadTask = Task { [weak self] in
            guard let self else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            let fileData: Data
            do {
                fileData = try Data(contentsOf: url, options: .mappedIfSafe)
            } catch {
                await MainActor.run {
                    self.apkUploadInProgress = false
                    self.apkUpdateError = true
                    self.apkUpdateStatus = "Could not open file: \(error.localizedDescription)"
                }
                return
            }

            let fileName = url.lastPathComponent.isEmpty ? "update.apk" : url.lastPathComponent
            let lower = fileName.lowercased()
            guard lower.hasSuffix(".apk") || lower.hasSuffix(".zip") else {
                await MainActor.run {
                    self.apkUploadInProgress = false
                    self.apkUpdateError = true
                    self.apkUpdateStatus = "Please select an .apk file or a GitHub Actions .zip bundle."
                }
                return
            }

            let maxBytes = 150 * 1024 * 1024
            guard !fileData.isEmpty && fileData.count <= maxBytes else {
                await MainActor.run {
                    self.apkUploadInProgress = false
                    self.apkUpdateError = true
                    self.apkUpdateStatus = "File must be between 1 byte and 150 MB."
                }
                return
            }

            let digest = SHA256.hash(data: fileData)
            let shaHex = digest.map { String(format: "%02x", $0) }.joined()
            let totalBytes = Int64(fileData.count)

            await MainActor.run {
                self.apkUpdateStatus = "Uploading \(fileName)..."
                self.sendEnvelope(
                    SignalingEnvelope(
                        type: "APK_UPLOAD_START",
                        deviceId: self.deviceId,
                        requestId: reqId,
                        apkFileName: fileName,
                        apkSizeBytes: totalBytes,
                        apkSha256: shaHex
                    )
                )
            }

            let chunkSize = 256 * 1024
            var offset = 0
            var chunkIndex: UInt32 = 0
            while offset < fileData.count {
                if Task.isCancelled { return }
                let end = min(fileData.count, offset + chunkSize)
                let slice = fileData.subdata(in: offset..<end)

                var packet = Data(capacity: 8 + slice.count)
                packet.append(UInt8((ActorConstants.apkUploadMagic >> 8) & 0xFF))
                packet.append(UInt8(ActorConstants.apkUploadMagic & 0xFF))
                packet.append(1) // protocol v1
                packet.append(0)
                var idxBE = chunkIndex.bigEndian
                packet.append(Data(bytes: &idxBE, count: 4))
                packet.append(slice)

                let sendErr: Error? = await withCheckedContinuation { continuation in
                    wsTask.send(.data(packet)) { error in
                        continuation.resume(returning: error)
                    }
                }
                if let sendErr {
                    await MainActor.run {
                        self.apkUploadInProgress = false
                        self.apkUpdateError = true
                        self.apkUpdateStatus = "Upload interrupted: \(sendErr.localizedDescription)"
                    }
                    return
                }

                offset = end
                chunkIndex &+= 1
                let pct = Double(offset) / Double(fileData.count)
                await MainActor.run {
                    if self.apkUploadInProgress {
                        self.apkUploadProgress = pct
                        self.apkUpdateStatus = "Uploading \(fileName) (\(Int(pct * 100))%)..."
                    }
                }
            }

            if Task.isCancelled { return }
            await MainActor.run {
                self.apkUploadProgress = 1.0
                self.apkUpdateStatus = "Verifying APK package on Android..."
                self.sendEnvelope(
                    SignalingEnvelope(
                        type: "APK_UPLOAD_FINISH",
                        deviceId: self.deviceId,
                        requestId: reqId
                    )
                )
            }
        }
    }

    func confirmInstallStagedApk() {
        guard let staged = stagedApkUpdate else { return }
        guard connectionState == .connected else {
            apkUpdateError = true
            apkUpdateStatus = "Not connected to Android phone."
            return
        }
        // Snapshot trusted pairing to Keychain before Android restarts during update
        isManualUnpair = false
        defaults.set(true, forKey: Keys.isBound)
        persistPeerConfigToKeychain()
        CallHaptics.controlTap()
        stagedApkUpdate = nil
        apkUpdateError = false
        apkUpdateStatus = "Starting silent root install for v\(staged.versionName)..."
        sendEnvelope(
            SignalingEnvelope(
                type: "APK_UPDATE_INSTALL",
                deviceId: deviceId,
                requestId: staged.requestId
            )
        )
    }

    func cancelStagedApk() {
        apkUploadTask?.cancel()
        let reqId = stagedApkUpdate?.requestId
        stagedApkUpdate = nil
        apkUploadInProgress = false
        apkUploadProgress = 0
        apkUpdateError = false
        apkUpdateStatus = "Update cancelled."
        guard connectionState == .connected else { return }
        sendEnvelope(
            SignalingEnvelope(
                type: "APK_UPDATE_CANCEL",
                deviceId: deviceId,
                requestId: reqId
            )
        )
    }

    func handleIncomingBinary(_ data: Data) {
        guard data.count > 12,
              data[0] == UInt8((ActorConstants.screenMagic >> 8) & 0xFF),
              data[1] == UInt8(ActorConstants.screenMagic & 0xFF) else {
            return
        }
        let version = data[2]
        let flags = data[3]
        let width = (Int(data[4]) << 8) | Int(data[5])
        let height = (Int(data[6]) << 8) | Int(data[7])
        let seq = (UInt32(data[8]) << 24) | (UInt32(data[9]) << 16) | (UInt32(data[10]) << 8) | UInt32(data[11])
        let payload = data.subdata(in: 12..<data.count)

        // v2 = Hardware H.264 Annex-B (zero-copy VideoToolbox + AVSampleBufferDisplayLayer!)
        if version == 2 {
            let isKey = (flags & 0x01) != 0
            H264MirrorDecoder.shared.enqueueAnnexBFrame(payload, isKeyframe: isKey)
            Task { @MainActor [weak self] in
                guard let self, self.mirrorActive else { return }
                if !self.mirrorUsingH264 {
                    self.mirrorUsingH264 = true
                }
                if width > 0 && height > 0 && (Int(self.mirrorResolution.width) != width || Int(self.mirrorResolution.height) != height) {
                    self.mirrorResolution = CGSize(width: width, height: height)
                }
            }
            return
        }

        // v1 = Legacy JPEG fallback
        guard version == 1 else { return }
        mirrorSeqLock.lock()
        if seq > mirrorLatestIncomingSeq || mirrorLatestIncomingSeq - seq > 50 {
            mirrorLatestIncomingSeq = seq
        }
        mirrorSeqLock.unlock()

        mirrorDecodeQueue.async { [weak self] in
            guard let self else { return }
            self.mirrorSeqLock.lock()
            let latest = self.mirrorLatestIncomingSeq
            self.mirrorSeqLock.unlock()
            if latest > seq && latest - seq < 50 {
                return
            }
            guard let img = UIImage(data: payload) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.mirrorActive else { return }
                guard seq >= self.mirrorHighestDecodedSeq || self.mirrorHighestDecodedSeq - seq > 50 else { return }
                self.mirrorHighestDecodedSeq = seq
                self.mirrorFrame = img
                if width > 0 && height > 0 {
                    self.mirrorResolution = CGSize(width: width, height: height)
                }
                let now = CFAbsoluteTimeGetCurrent()
                self.mirrorFrameTimestamps.append(now)
                self.mirrorFrameTimestamps.removeAll { now - $0 > 1.5 }
                if self.mirrorFrameTimestamps.count >= 2,
                   let first = self.mirrorFrameTimestamps.first {
                    let span = max(0.25, now - first)
                    self.mirrorFps = Double(self.mirrorFrameTimestamps.count - 1) / span
                }
            }
        }
    }

}
