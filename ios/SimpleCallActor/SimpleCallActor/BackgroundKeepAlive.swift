import Foundation
import AVFoundation

/// Optional low-power silent audio keep-alive so iOS keeps the local Wi-Fi/VPN WebSocket
/// reachable when the screen is locked (no PushKit server required).
/// Uses `.mixWithOthers` so it never pauses music, podcasts, or videos,
/// and pauses automatically whenever a real call or CallKit audio session is active.
final class BackgroundKeepAlive {
    static let shared = BackgroundKeepAlive()

    private let lock = NSLock()
    private var player: AVAudioPlayer?
    private var isEnabled = false
    private var isPausedForCall = false
    private var observerRegistered = false
    private var isCurrentlyPlaying = false

    var isActivelyRunning: Bool {
        lock.lock()
        let active = isEnabled && !isPausedForCall && isCurrentlyPlaying
        lock.unlock()
        return active
    }

    private init() {}

    func setEnabled(_ enabled: Bool) {
        lock.lock()
        isEnabled = enabled
        let shouldRegister = enabled && !observerRegistered
        if shouldRegister {
            observerRegistered = true
        }
        lock.unlock()
        if shouldRegister {
            let nc = NotificationCenter.default
            nc.addObserver(
                self,
                selector: #selector(handleInterruption(_:)),
                name: AVAudioSession.interruptionNotification,
                object: nil
            )
            nc.addObserver(
                self,
                selector: #selector(handleRouteChange(_:)),
                name: AVAudioSession.routeChangeNotification,
                object: nil
            )
            nc.addObserver(
                self,
                selector: #selector(handleMediaServicesReset(_:)),
                name: AVAudioSession.mediaServicesWereResetNotification,
                object: nil
            )
        }
        if enabled {
            startIfAllowed()
        } else {
            stopPlayer()
        }
    }

    func pauseForCall() {
        lock.lock()
        isPausedForCall = true
        lock.unlock()
        stopPlayer()
    }

    func resumeAfterCall() {
        lock.lock()
        isPausedForCall = false
        lock.unlock()
        startIfAllowed()
    }

    func ensureRunningIfEnabled() {
        lock.lock()
        let allowed = isEnabled && !isPausedForCall
        let playing = player?.isPlaying == true
        isCurrentlyPlaying = playing
        lock.unlock()
        guard allowed, !playing else { return }
        startIfAllowed()
    }

    private func startIfAllowed(forceRecreate: Bool = false) {
        lock.lock()
        guard isEnabled, !isPausedForCall else {
            isCurrentlyPlaying = false
            lock.unlock()
            return
        }
        let existingPlayer = forceRecreate ? nil : player
        if existingPlayer?.isPlaying == true {
            isCurrentlyPlaying = true
            lock.unlock()
            return
        }
        lock.unlock()

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            var activePlayer = existingPlayer
            if activePlayer == nil {
                let wavData = Self.makeSilentWav(sampleRate: 8000, durationSeconds: 2)
                let created = try AVAudioPlayer(data: wavData)
                // Pure zero PCM is completely silent; tiny gain prevents iOS from reclaiming a 0.0-muted player.
                created.volume = 0.01
                created.numberOfLoops = -1
                created.prepareToPlay()
                activePlayer = created
            }

            // Re-check state after blocking audio-session calls in case pauseForCall() raced
            lock.lock()
            let stillAllowed = isEnabled && !isPausedForCall
            if !stillAllowed {
                player = activePlayer
                isCurrentlyPlaying = false
                lock.unlock()
                activePlayer?.stop()
                return
            }
            lock.unlock()

            var started = activePlayer?.play() == true
            if !started {
                let wavData = Self.makeSilentWav(sampleRate: 8000, durationSeconds: 2)
                let recreated = try AVAudioPlayer(data: wavData)
                recreated.volume = 0.01
                recreated.numberOfLoops = -1
                recreated.prepareToPlay()
                activePlayer = recreated
                started = recreated.play()
            }

            lock.lock()
            let finalAllowed = isEnabled && !isPausedForCall
            player = activePlayer
            isCurrentlyPlaying = finalAllowed && started
            lock.unlock()
            if !finalAllowed {
                activePlayer?.stop()
            }
        } catch {
            lock.lock()
            isCurrentlyPlaying = false
            lock.unlock()
        }
    }

    private func stopPlayer() {
        lock.lock()
        player?.stop()
        isCurrentlyPlaying = false
        lock.unlock()
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
            return
        }
        if type == .ended {
            lock.lock()
            let canResume = isEnabled && !isPausedForCall
            lock.unlock()
            if canResume {
                startIfAllowed()
            }
        }
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        lock.lock()
        let canResume = isEnabled && !isPausedForCall
        lock.unlock()
        guard canResume else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.ensureRunningIfEnabled()
        }
    }

    @objc private func handleMediaServicesReset(_ notification: Notification) {
        lock.lock()
        player = nil
        isCurrentlyPlaying = false
        let canResume = isEnabled && !isPausedForCall
        lock.unlock()
        guard canResume else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.startIfAllowed(forceRecreate: true)
        }
    }

    /// Generates a minimal 16-bit mono silent PCM WAV buffer in memory.
    private static func makeSilentWav(sampleRate: UInt32, durationSeconds: UInt32) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = byteRate * durationSeconds
        let chunkSize = 36 + dataSize

        var data = Data(capacity: Int(44 + dataSize))
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        data.appendLE(chunkSize)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        data.appendLE(UInt32(16)) // PCM chunk size
        data.appendLE(UInt16(1))  // PCM format
        data.appendLE(numChannels)
        data.appendLE(sampleRate)
        data.appendLE(byteRate)
        data.appendLE(blockAlign)
        data.appendLE(bitsPerSample)
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        data.appendLE(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { bytes in
            append(contentsOf: bytes)
        }
    }
}
