import Foundation
import Darwin
import Network
import AVFoundation
#if canImport(AVFAudio)
import AVFAudio
#endif
import AudioToolbox
import CryptoKit
import os

/// Minimal os_unfair_lock wrapper allocated on the heap so Swift exclusivity (SE-0176) is always satisfied.
final class UnfairLock: @unchecked Sendable {
    private let raw: os_unfair_lock_t

    init() {
        raw = os_unfair_lock_t.allocate(capacity: 1)
        raw.initialize(to: os_unfair_lock())
    }

    deinit {
        raw.deinitialize(count: 1)
        raw.deallocate()
    }

    func lock() {
        os_unfair_lock_lock(raw)
    }

    func unlock() {
        os_unfair_lock_unlock(raw)
    }
}


/// Real-time safe circular jitter buffer for 16 kHz mono Int16 PCM downlink audio.
/// Tuned for click-free fluent Wi-Fi calls: 80ms cushion, 8-slot out-of-order reordering,
/// Opus PLC + 3ms crossfaded splice smoothing, continuous slew-limited speech gain, and
/// gentle noise expansion between words (eliminates "kt ktt" threshold & boundary clicks).
final class PcmJitterRingBuffer: @unchecked Sendable {
    private let lock = UnfairLock()
    private let capacity: Int
    private let minPrebuffer: Int
    private let maxPrebuffer: Int
    private var adaptivePrebuffer: Int
    private var adaptiveMaxBuffered: Int
    private var adaptiveReorderCap: Int
    private var lastPacketArrivalAt: CFAbsoluteTime = 0
    private var smoothedJitterMs: Double = 8.0
    private var samples: [Int16]
    private var renderScratch: [Float]
    private var readIndex: Int = 0
    private var writeIndex: Int = 0
    private var count: Int = 0
    private var primed: Bool = false
    private var lastSample: Float = 0.0
    private var resumeFadeSamplesRemaining: Int = 0
    private var resumeFromSample: Float = 0.0
    private var underrunSamples: Int = 0
    private var hasSeq: Bool = false
    private var expectedSeq: UInt32 = 0
    private struct BufferedAudioPacket {
        let flags: UInt8
        let payload: Data
        let isPreDecoded: Bool
    }

    private enum PendingDecodeOp {
        case frame(BufferedAudioPacket)
        case fec(flags: UInt8, payload: Data)
        case conceal(sampleCount: Int)
    }

    private var reorderSlots: [UInt32: BufferedAudioPacket] = [:]
    // Zero-alloc soft bass boost + DC blocker + gentle continuous speech leveling
    private var dcPrevIn: Float = 0.0
    private var dcPrevOut: Float = 0.0
    private var bassLp: Float = 0.0
    private var envLevel: Float = 0.02
    private var smoothGain: Float = 1.35
    private var gateGain: Float = 1.0
    private var renderCalls: UInt64 = 0
    private var adaptiveOpus = AdaptiveOpusController()
    private var smoothedFillSamples: Double = Double(ActorConstants.samplesPerFrame * 4)
    private var readPhase: Double = 0.0
    private var driftRate: Double = 1.0
    private var prevDriftSample: Float = 0.0
    private var driftScratch: [Float]
    var onAdaptiveCodecHint: ((Int32, Int32, Int32) -> Void)?

    init(
        capacity: Int = ActorConstants.samplesPerFrame * 24,      // 480ms ring headroom
        targetPrebuffer: Int = ActorConstants.samplesPerFrame * 2, // 40ms initial cushion for crisp low-latency calls
        maxBuffered: Int = ActorConstants.samplesPerFrame * 7      // 140ms initial cap
    ) {
        self.capacity = capacity
        self.minPrebuffer = ActorConstants.samplesPerFrame * 2     // 40ms strong Hotspot floor
        self.maxPrebuffer = ActorConstants.samplesPerFrame * 4     // 80ms weak Wi-Fi ceiling
        self.adaptivePrebuffer = min(max(targetPrebuffer, self.minPrebuffer), self.maxPrebuffer)
        self.adaptiveMaxBuffered = max(maxBuffered, self.adaptivePrebuffer * 2)
        self.adaptiveReorderCap = 3
        self.samples = [Int16](repeating: 0, count: capacity)
        self.renderScratch = [Float](repeating: 0.0, count: 4096)
        self.driftScratch = [Float](repeating: 0.0, count: 4128)
    }

    private func updateAdaptiveTargetsLocked(now: CFAbsoluteTime) {
        if lastPacketArrivalAt > 0 {
            let deltaMs = (now - lastPacketArrivalAt) * 1000.0
            if deltaMs > 0.0 && deltaMs < 250.0 {
                let instJitter = abs(deltaMs - 20.0)
                let alpha = instJitter > smoothedJitterMs ? 0.20 : 0.08
                smoothedJitterMs = min(60.0, smoothedJitterMs + alpha * (instJitter - smoothedJitterMs))
                applyAdaptiveProfileLocked()
            }
        }
        lastPacketArrivalAt = now
    }

    private func bumpJitterLocked(byMs deltaMs: Double) {
        smoothedJitterMs = min(60.0, smoothedJitterMs + deltaMs)
        applyAdaptiveProfileLocked()
    }

    private func applyAdaptiveProfileLocked() {
        let frame = ActorConstants.samplesPerFrame
        if smoothedJitterMs < 6.0 {
            // Dedicated Hotspot plain call mode: ultra-low delay
            adaptivePrebuffer = max(minPrebuffer, frame * 2) // 40ms
            adaptiveMaxBuffered = frame * 5                  // 100ms
            adaptiveReorderCap = 2                           // 40ms
        } else if smoothedJitterMs < 18.0 {
            // Normal 2.4 GHz link
            adaptivePrebuffer = max(minPrebuffer, frame * 2) // 40ms
            adaptiveMaxBuffered = frame * 7                  // 140ms
            adaptiveReorderCap = 3                           // 60ms
        } else if smoothedJitterMs < 35.0 {
            // Noisy Wi-Fi
            adaptivePrebuffer = min(maxPrebuffer, frame * 3) // 60ms
            adaptiveMaxBuffered = frame * 8                  // 160ms
            adaptiveReorderCap = 3                           // 60ms
        } else {
            // Weak link ceiling
            adaptivePrebuffer = maxPrebuffer                 // 80ms
            adaptiveMaxBuffered = frame * 10                 // 200ms
            adaptiveReorderCap = 4                           // 80ms
        }
    }

    func reset() {
        lock.lock()
        readIndex = 0
        writeIndex = 0
        count = 0
        primed = false
        lastSample = 0.0
        resumeFadeSamplesRemaining = 0
        resumeFromSample = 0.0
        underrunSamples = 0
        hasSeq = false
        expectedSeq = 0
        lastPacketArrivalAt = 0
        smoothedJitterMs = 6.0
        adaptivePrebuffer = ActorConstants.samplesPerFrame * 2
        adaptiveMaxBuffered = ActorConstants.samplesPerFrame * 7
        adaptiveReorderCap = 3
        reorderSlots.removeAll(keepingCapacity: true)
        dcPrevIn = 0.0
        dcPrevOut = 0.0
        bassLp = 0.0
        envLevel = 0.02
        smoothGain = 1.35
        gateGain = 1.0
        renderCalls = 0
        adaptiveOpus.reset()
        smoothedFillSamples = Double(ActorConstants.samplesPerFrame * 2)
        readPhase = 0.0
        driftRate = 1.0
        prevDriftSample = 0.0
        lock.unlock()
    }

    func currentRenderCount() -> UInt64 {
        lock.lock()
        let countValue = renderCalls
        lock.unlock()
        return countValue
    }

    private func enqueuePcmLocked(_ pcm: Data) {
        let sampleCount = pcm.count / 2
        guard sampleCount > 0 else { return }
        pcm.withUnsafeBytes { rawPtr in
            let byteCount = sampleCount * 2
            guard rawPtr.count >= byteCount else { return }
            for i in 0..<sampleCount {
                let lo = UInt16(rawPtr[i * 2])
                let hi = UInt16(rawPtr[i * 2 + 1]) << 8
                let sample = Int16(bitPattern: lo | hi)
                if count == capacity {
                    readIndex = (readIndex + 1) % capacity
                    count -= 1
                }
                samples[writeIndex] = sample
                writeIndex = (writeIndex + 1) % capacity
                count += 1
            }
        }
    }

    private func concealLocked(sampleCount: Int, plcData: Data?) {
        if let plcData, plcData.count >= 2 {
            enqueuePcmLocked(plcData)
            return
        }
        let concealCount = min(ActorConstants.samplesPerFrame, sampleCount)
        var decay = Float(count > 0 ? samples[(writeIndex - 1 + capacity) % capacity] : 0)
        for _ in 0..<concealCount {
            decay *= 0.96
            if count == capacity {
                readIndex = (readIndex + 1) % capacity
                count -= 1
            }
            samples[writeIndex] = Int16(max(-32767, min(32767, decay)))
            writeIndex = (writeIndex + 1) % capacity
            count += 1
        }
    }

    func push(seq: UInt32, pcm: Data, concealProvider: (() -> Data?)? = nil) {
        guard pcm.count >= 2 else { return }
        pushRaw(
            seq: seq,
            flags: 0,
            payload: pcm,
            isPreDecoded: true,
            decodeProvider: nil,
            fecProvider: nil,
            concealProvider: concealProvider
        )
    }

    /// Reorders encrypted-verified frames strictly by sequence number *outside* the render lock
    /// before invoking Opus decoding, preventing SILK predictor corruption and recovering single
    /// dropped frames with in-band FEC before falling back to blind PLC.
    func pushRaw(
        seq: UInt32,
        flags: UInt8,
        payload: Data,
        isPreDecoded: Bool = false,
        decodeProvider: ((UInt8, Data) -> Data?)?,
        fecProvider: ((UInt8, Data) -> Data?)?,
        concealProvider: (() -> Data?)?
    ) {
        guard !payload.isEmpty else { return }
        let incoming = BufferedAudioPacket(flags: flags, payload: payload, isPreDecoded: isPreDecoded)
        let now = CFAbsoluteTimeGetCurrent()
        var pendingOps: [PendingDecodeOp] = []
        var resetRing = false
        var adaptiveHint: AdaptiveOpusTarget? = nil
        var windowRx = 0
        var windowLost = 0

        lock.lock()
        updateAdaptiveTargetsLocked(now: now)
        if !hasSeq {
            hasSeq = true
            expectedSeq = seq &+ 1
            windowRx += 1
            pendingOps.append(.frame(incoming))
        } else {
            let delta = Int32(bitPattern: seq &- expectedSeq)
            if delta == 0 {
                windowRx += 1
                pendingOps.append(.frame(incoming))
                expectedSeq = expectedSeq &+ 1
                while let nextPkt = reorderSlots.removeValue(forKey: expectedSeq) {
                    windowRx += 1
                    pendingOps.append(.frame(nextPkt))
                    expectedSeq = expectedSeq &+ 1
                }
            } else if delta < 0 && delta > -40 {
                // Late / duplicate packet already emitted
                lock.unlock()
                return
            } else if delta <= -40 || delta > 40 {
                // Stream restarted or jumped significantly
                resetRing = true
                reorderSlots.removeAll(keepingCapacity: true)
                adaptiveOpus.reset()
                expectedSeq = seq &+ 1
                windowRx += 1
                pendingOps.append(.frame(incoming))
            } else {
                // Slightly ahead (out-of-order 2.4 GHz Wi-Fi packet): adaptively hold 4–8 slots (80–160ms)
                if reorderSlots[seq] == nil {
                    reorderSlots[seq] = incoming
                }
                while reorderSlots.count > adaptiveReorderCap {
                    if let nextPkt = reorderSlots.removeValue(forKey: expectedSeq) {
                        windowRx += 1
                        pendingOps.append(.frame(nextPkt))
                        expectedSeq = expectedSeq &+ 1
                    } else if let minKey = reorderSlots.keys.min(by: { Int32(bitPattern: $0 &- expectedSeq) < Int32(bitPattern: $1 &- expectedSeq) }),
                              let minPkt = reorderSlots.removeValue(forKey: minKey) {
                        let gap = Int32(bitPattern: minKey &- expectedSeq)
                        if gap > 0 && gap <= 4 {
                            windowLost += Int(gap)
                            bumpJitterLocked(byMs: 6.0)
                            if gap > 1 {
                                for _ in 0..<(gap - 1) {
                                    pendingOps.append(.conceal(sampleCount: ActorConstants.samplesPerFrame))
                                }
                            }
                            if !minPkt.isPreDecoded && (minPkt.flags & 0x04) != 0 {
                                pendingOps.append(.fec(flags: minPkt.flags, payload: minPkt.payload))
                            } else {
                                pendingOps.append(.conceal(sampleCount: ActorConstants.samplesPerFrame))
                            }
                        } else if gap > 4 {
                            windowLost += min(12, Int(gap))
                        }
                        expectedSeq = minKey &+ 1
                        windowRx += 1
                        pendingOps.append(.frame(minPkt))
                        while let nextPkt = reorderSlots.removeValue(forKey: expectedSeq) {
                            windowRx += 1
                            pendingOps.append(.frame(nextPkt))
                            expectedSeq = expectedSeq &+ 1
                        }
                    } else {
                        break
                    }
                }
            }
        }
        adaptiveHint = adaptiveOpus.recordWindow(received: windowRx, lost: windowLost, smoothedJitterMs: smoothedJitterMs, now: now)
        lock.unlock()

        if let hint = adaptiveHint {
            onAdaptiveCodecHint?(hint.bitrateBps, hint.packetLossPercent, hint.complexity)
        }

        guard !pendingOps.isEmpty || resetRing else { return }

        // Decode strictly in sequence order outside UnfairLock so audio render thread never blocks.
        var decodedFrames: [(pcm: Data?, concealCount: Int)] = []
        decodedFrames.reserveCapacity(pendingOps.count)
        for op in pendingOps {
            switch op {
            case .frame(let pkt):
                if pkt.isPreDecoded {
                    decodedFrames.append((pkt.payload, 0))
                } else if let pcm = decodeProvider?(pkt.flags, pkt.payload), pcm.count >= 2 {
                    decodedFrames.append((pcm, 0))
                }
            case .fec(let f, let data):
                if let recovered = fecProvider?(f, data), recovered.count >= 2 {
                    decodedFrames.append((recovered, 0))
                } else if let plc = concealProvider?(), plc.count >= 2 {
                    decodedFrames.append((plc, 0))
                } else {
                    decodedFrames.append((nil, ActorConstants.samplesPerFrame))
                }
            case .conceal(let sc):
                if let plc = concealProvider?(), plc.count >= 2 {
                    decodedFrames.append((plc, 0))
                } else {
                    decodedFrames.append((nil, sc))
                }
            }
        }

        lock.lock()
        if resetRing {
            readIndex = 0
            writeIndex = 0
            count = 0
            primed = false
            readPhase = 0.0
            driftRate = 1.0
            prevDriftSample = 0.0
            resumeFadeSamplesRemaining = 48
            resumeFromSample = lastSample
        }
        for item in decodedFrames {
            if let pcm = item.pcm {
                enqueuePcmLocked(pcm)
            } else {
                concealLocked(sampleCount: item.concealCount, plcData: nil)
            }
        }

        // Trim oldest samples with a 48-sample (3ms) crossfade so adaptive latency cap never clicks
        if count > adaptiveMaxBuffered {
            let drop = count - adaptivePrebuffer
            let xfade = min(48, min(drop, count - drop))
            let newRead = (readIndex + drop) % capacity
            if xfade > 0 {
                for k in 0..<xfade {
                    let oldIdx = (readIndex + k) % capacity
                    let newIdx = (newRead + k) % capacity
                    let t = Float(k + 1) / Float(xfade + 1)
                    let blended = (1.0 - t) * Float(samples[oldIdx]) + t * Float(samples[newIdx])
                    samples[newIdx] = Int16(max(-32767, min(32767, blended)))
                }
            }
            readIndex = newRead
            count -= drop
        }

        if !primed && count >= adaptivePrebuffer {
            primed = true
            underrunSamples = 0
        }
        lock.unlock()
    }

    func render(into dst: UnsafeMutablePointer<Float>, frameCount: Int) {
        let cap = capacity
        var localLast: Float = 0.0
        var localResumeRem: Int = 0
        var localResumeFrom: Float = 0.0
        var localUnderrun: Int = 0
        let n = min(frameCount, renderScratch.count)

        lock.lock()
        renderCalls &+= 1
        if !primed {
            if count >= adaptivePrebuffer {
                primed = true
                underrunSamples = 0
                resumeFadeSamplesRemaining = 48
                resumeFromSample = lastSample
            } else {
                lock.unlock()
                for i in 0..<frameCount {
                    dst[i] = 0.0
                }
                return
            }
        }

        // Responsive clock-drift micro-resampling (±0.4% max, < 7 cents) keeps iOS & Android
        // audio clocks locked tight over long calls so delay never creeps upward.
        smoothedFillSamples += 0.04 * (Double(count) - smoothedFillSamples)
        let targetFill = Double(adaptivePrebuffer)
        let deadband = Double(ActorConstants.samplesPerFrame) * 0.75
        let fillErr = smoothedFillSamples - targetFill
        let desiredRate: Double
        if abs(fillErr) <= deadband {
            desiredRate = 1.0
        } else {
            desiredRate = max(0.996, min(1.004, 1.0 + fillErr / (Double(ActorConstants.samplesPerFrame) * 600.0)))
        }
        driftRate += 0.04 * (desiredRate - driftRate)
        let activeRate = driftRate
        let useDriftResample = (n > 1) && (abs(activeRate - 1.0) >= 0.00005) && (count > n + 4)

        var localCount = count
        var localRead = readIndex
        localLast = lastSample
        localResumeRem = resumeFadeSamplesRemaining
        localResumeFrom = resumeFromSample
        localUnderrun = underrunSamples

        if useDriftResample {
            let needed = min(driftScratch.count, Int(ceil(readPhase + Double(n) * activeRate)) + 2)
            let consume = Int(readPhase + Double(n) * activeRate)
            if needed <= driftScratch.count && localCount >= max(needed, consume + 1) {
                for j in 0..<needed {
                    let s = Float(samples[(localRead + j) % cap]) / 32768.0
                    driftScratch[j] = s
                }
                var pos = readPhase
                var prevS = prevDriftSample
                for i in 0..<n {
                    let idx = Int(pos)
                    let frac = Float(pos - Double(idx))
                    let s0 = idx <= 0 ? prevS : driftScratch[idx - 1]
                    let s1 = driftScratch[idx]
                    var raw = s0 + (s1 - s0) * frac
                    if localUnderrun > 0 {
                        localResumeRem = 48
                        localResumeFrom = localLast
                        localUnderrun = 0
                    }
                    if localResumeRem > 0 {
                        let t = Float(49 - localResumeRem) / 49.0
                        raw = localResumeFrom * (1.0 - t) + raw * t
                        localResumeRem -= 1
                    }
                    localLast = raw
                    renderScratch[i] = raw
                    pos += activeRate
                }
                let actualConsume = max(0, min(localCount, Int(floor(pos))))
                prevDriftSample = actualConsume > 0 ? driftScratch[min(actualConsume - 1, needed - 1)] : prevS
                readPhase = max(0.0, min(0.9999, pos - Double(actualConsume)))
                localRead = (localRead + actualConsume) % cap
                localCount -= actualConsume
            } else {
                readPhase = 0.0
                for i in 0..<n {
                    var raw: Float
                    if localCount > 0 {
                        let s = Float(samples[localRead]) / 32768.0
                        localRead += 1
                        if localRead == cap { localRead = 0 }
                        localCount -= 1
                        if localUnderrun > 0 {
                            localResumeRem = 48
                            localResumeFrom = localLast
                            localUnderrun = 0
                        }
                        if localResumeRem > 0 {
                            let t = Float(49 - localResumeRem) / 49.0
                            raw = localResumeFrom * (1.0 - t) + s * t
                            localResumeRem -= 1
                        } else {
                            raw = s
                        }
                        localLast = raw
                    } else {
                        localLast *= 0.96
                        raw = localLast
                        localUnderrun += 1
                    }
                    renderScratch[i] = raw
                }
                prevDriftSample = localLast
            }
        } else {
            readPhase = 0.0
            for i in 0..<n {
                var raw: Float
                if localCount > 0 {
                    let s = Float(samples[localRead]) / 32768.0
                    localRead += 1
                    if localRead == cap { localRead = 0 }
                    localCount -= 1
                    if localUnderrun > 0 {
                        localResumeRem = 48
                        localResumeFrom = localLast
                        localUnderrun = 0
                    }
                    if localResumeRem > 0 {
                        let t = Float(49 - localResumeRem) / 49.0
                        raw = localResumeFrom * (1.0 - t) + s * t
                        localResumeRem -= 1
                    } else {
                        raw = s
                    }
                    localLast = raw
                } else {
                    localLast *= 0.96
                    raw = localLast
                    localUnderrun += 1
                }
                renderScratch[i] = raw
            }
            prevDriftSample = localLast
        }

        readIndex = localRead
        count = localCount
        lastSample = localLast
        resumeFadeSamplesRemaining = localResumeRem
        resumeFromSample = localResumeFrom
        underrunSamples = localUnderrun
        // Only re-prime if genuinely dry for > 200ms so transient Wi-Fi double-talk jitter never cuts syllables
        if localUnderrun > ActorConstants.samplesPerFrame * 10 {
            bumpJitterLocked(byMs: 8.0)
            primed = false
            underrunSamples = 0
            readPhase = 0.0
        }
        lock.unlock()

        // Balanced RX DSP outside lock (avoids stacked clipping with Android's VoiceBoostProcessor)
        let dcCoeff: Float = 0.992
        let bassAlpha: Float = 0.085   // ~220 Hz 1-pole low-pass at 16 kHz
        let bassBoost: Float = 0.14
        let idleGain: Float = 1.05
        let baseGain: Float = 1.15
        let maxAutoGain: Float = 1.48

        for i in 0..<n {
            let raw = renderScratch[i]

            let dcOut = raw - dcPrevIn + dcCoeff * dcPrevOut
            dcPrevIn = raw
            dcPrevOut = dcOut

            bassLp += bassAlpha * (dcOut - bassLp)
            let warmed = dcOut + bassBoost * bassLp

            let absVal = warmed < 0 ? -warmed : warmed
            let envCoeff: Float = absVal > envLevel ? 0.006 : 0.00035
            envLevel += envCoeff * (absVal - envLevel)

            gateGain = 1.0

            let speechRatio = max(0.0, min(1.0, (envLevel - 0.005) / 0.015))
            let desiredAuto = min(maxAutoGain, max(baseGain, (0.19 / max(0.018, envLevel)) * 0.58))
            let targetGain = idleGain + speechRatio * (desiredAuto - idleGain)
            smoothGain += 0.0004 * (targetGain - smoothGain)

            let boosted = warmed * smoothGain * gateGain
            let limited: Float
            if boosted > 0.78 {
                limited = 0.78 + 0.20 * tanhf((boosted - 0.78) / 0.20)
            } else if boosted < -0.78 {
                limited = -0.78 + 0.20 * tanhf((boosted + 0.78) / 0.20)
            } else {
                limited = boosted
            }
            dst[i] = max(-0.98, min(0.98, limited))
        }
        if n < frameCount {
            for i in n..<frameCount {
                dst[i] = 0.0
            }
        }
    }
}

/// Allocation-free phase-accumulating resampler with DC blocker, anti-aliasing low-pass
/// decimation, and continuous slew-limited AGC converting any AVAudioPCMBuffer into crisp
/// 16 kHz mono little-endian Int16 PCM bytes with zero between-word click artifacts.
final class PcmMicResampler {
    private let boostLock = UnfairLock()
    private var boostEnabled: Bool = true
    private var phase: Double = 0.0
    private var prevSample: Float = 0.0
    private var dcPrevIn: Float = 0.0
    private var dcPrevOut: Float = 0.0
    private var agcEnv: Float = 0.03
    private var smoothMicGain: Float = 2.2
    private var micGateGain: Float = 1.0
    private var initialized: Bool = false

    func setBoostEnabled(_ enabled: Bool) {
        boostLock.lock()
        boostEnabled = enabled
        boostLock.unlock()
    }

    func reset() {
        phase = 0.0
        prevSample = 0.0
        dcPrevIn = 0.0
        dcPrevOut = 0.0
        agcEnv = 0.03
        boostLock.lock()
        let boosted = boostEnabled
        boostLock.unlock()
        smoothMicGain = boosted ? 2.2 : 1.4
        micGateGain = 1.0
        initialized = false
    }

    func convertTo16kHzInt16Data(_ buffer: AVAudioPCMBuffer) -> (data: Data, peakAbs: Float)? {
        let frameCount = Int(buffer.frameLength)
        let format = buffer.format
        let srcRate = format.sampleRate
        let channels = Int(format.channelCount)
        guard frameCount > 0, srcRate > 0, channels > 0 else { return nil }

        let targetRate = ActorConstants.sampleRate
        let step = srcRate / targetRate

        var mono = [Float](repeating: 0, count: frameCount)
        if format.commonFormat == .pcmFormatFloat32, let channelData = buffer.floatChannelData {
            if format.isInterleaved {
                let src = channelData[0]
                let invCh = 1.0 / Float(channels)
                for i in 0..<frameCount {
                    var sum: Float = 0
                    let base = i * channels
                    for c in 0..<channels { sum += src[base + c] }
                    mono[i] = sum * invCh
                }
            } else if channels == 1 {
                let src = channelData[0]
                for i in 0..<frameCount { mono[i] = src[i] }
            } else {
                let invCh = 1.0 / Float(channels)
                for i in 0..<frameCount {
                    var sum: Float = 0
                    for c in 0..<channels { sum += channelData[c][i] }
                    mono[i] = sum * invCh
                }
            }
        } else if format.commonFormat == .pcmFormatInt16, let channelData = buffer.int16ChannelData {
            let scale: Float = 1.0 / 32768.0
            if format.isInterleaved {
                let src = channelData[0]
                let invCh = scale / Float(channels)
                for i in 0..<frameCount {
                    var sum: Float = 0
                    let base = i * channels
                    for c in 0..<channels { sum += Float(src[base + c]) }
                    mono[i] = sum * invCh
                }
            } else if channels == 1 {
                let src = channelData[0]
                for i in 0..<frameCount { mono[i] = Float(src[i]) * scale }
            } else {
                let invCh = scale / Float(channels)
                for i in 0..<frameCount {
                    var sum: Float = 0
                    for c in 0..<channels { sum += Float(channelData[c][i]) }
                    mono[i] = sum * invCh
                }
            }
        } else {
            return nil
        }

        // 1-pole DC blocker removes sub-audible mic offset / wind rumble before decimation
        let dcCoeff: Float = 0.995
        for i in 0..<frameCount {
            let x = mono[i]
            let y = x - dcPrevIn + dcCoeff * dcPrevOut
            dcPrevIn = x
            dcPrevOut = y
            mono[i] = y
        }

        if !initialized {
            prevSample = mono[0]
            initialized = true
        }

        let estimatedOut = Int(Double(frameCount) / step) + 4
        var outBytes = [UInt8]()
        outBytes.reserveCapacity(estimatedOut * 2)

        var pos = phase
        let maxPos = Double(frameCount)
        var peakAbs: Float = 0
        boostLock.lock()
        let boostActive = boostEnabled
        boostLock.unlock()
        // Tuned to stay clean without triggering Android/carrier double-talk AEC ducking
        let baseMicGain: Float = boostActive ? 1.45 : 1.15
        let maxMicGain: Float = boostActive ? 2.35 : 1.65
        let targetLevel: Float = boostActive ? 0.21 : 0.17
        let speechStart: Float = boostActive ? 0.0018 : 0.0030
        let speechSpan: Float = boostActive ? 0.006 : 0.010
        let envAttack: Float = boostActive ? 0.010 : 0.008
        let envRelease: Float = boostActive ? 0.00025 : 0.00035
        let gainSmooth: Float = boostActive ? 0.0014 : 0.0010
        let gateOpen: Float = boostActive ? 0.0022 : 0.0040
        let gateClose: Float = boostActive ? 0.0008 : 0.0012
        let gateFloor: Float = boostActive ? 0.94 : 0.96
        let limiterKnee: Float = boostActive ? 0.78 : 0.82
        let limiterHeadroom: Float = 0.98 - limiterKnee
        let useAntiAlias = step > 1.05
        while pos < maxPos {
            let raw: Float
            if useAntiAlias {
                let winStart = max(0, Int(floor(pos)))
                let winEnd = min(frameCount, max(winStart + 1, Int(ceil(pos + step))))
                var sum: Float = 0
                for k in winStart..<winEnd { sum += mono[k] }
                raw = sum / Float(winEnd - winStart)
            } else {
                let idx = Int(floor(pos))
                let frac = Float(pos - Double(idx))
                let s0: Float = idx <= 0 ? prevSample : mono[idx - 1]
                let s1: Float = idx < frameCount ? mono[idx] : mono[frameCount - 1]
                raw = s0 + (s1 - s0) * frac
            }
            let absRaw = raw < 0 ? -raw : raw
            if absRaw > peakAbs { peakAbs = absRaw }

            // Continuous smoothed envelope & slew-limited gain (never snaps at zero-crossings)
            let coeff: Float = absRaw > agcEnv ? envAttack : envRelease
            agcEnv += coeff * (absRaw - agcEnv)

            let speechRatio = max(0.0, min(1.0, (agcEnv - speechStart) / speechSpan))
            let desiredAuto = min(maxMicGain, max(baseMicGain, targetLevel / max(0.010, agcEnv)))
            let targetGain = baseMicGain + speechRatio * (desiredAuto - baseMicGain)
            smoothMicGain += gainSmooth * (targetGain - smoothMicGain)

            // Smooth noise gate keeps quiet room pauses clean without boosting background hiss
            let targetGate: Float
            if agcEnv >= gateOpen {
                targetGate = 1.0
            } else if agcEnv <= gateClose {
                targetGate = gateFloor
            } else {
                targetGate = gateFloor + (1.0 - gateFloor) * ((agcEnv - gateClose) / (gateOpen - gateClose))
            }
            micGateGain += 0.0025 * (targetGate - micGateGain)

            let boosted = raw * smoothMicGain * micGateGain
            // Soft-knee tanh limiter prevents harsh clipping so Opus stays crisp and distortion-free
            let limited: Float
            if boosted > limiterKnee {
                limited = limiterKnee + limiterHeadroom * tanhf((boosted - limiterKnee) / limiterHeadroom)
            } else if boosted < -limiterKnee {
                limited = -limiterKnee + limiterHeadroom * tanhf((boosted + limiterKnee) / limiterHeadroom)
            } else {
                limited = boosted
            }
            let clamped = max(-0.98, min(0.98, limited))
            let intVal = Int16(clamped * 32767.0)
            let bits = UInt16(bitPattern: intVal)
            outBytes.append(UInt8(bits & 0xFF))
            outBytes.append(UInt8((bits >> 8) & 0xFF))
            pos += step
        }

        phase = pos - maxPos
        prevSample = mono[frameCount - 1]
        return outBytes.isEmpty ? nil : (Data(outBytes), peakAbs)
    }
}

final class IosUdpAudioBridge {
    private static let sessionGenLock = UnfairLock()
    private static var activeSessionGeneration: UInt64 = 0

    private let hostIp: String
    private let port: UInt16
    private let sessionGeneration: UInt64
    private var connection: NWConnection
    private var usedBoundPort = true
    private var connectionReady = false
    private var connectionAttemptId: UInt64 = 1
    private var receivingOnConnId: UInt64 = 0
    private let cipher: UdpAudioCipher
    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private let jitterBuffer = PcmJitterRingBuffer()
    private let micResampler = PcmMicResampler()
    // Standard Float32 format for AVAudioSourceNode -> mainMixerNode (continuous CoreAudio SRC)
    private let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: ActorConstants.sampleRate, channels: 1)!
    private var txSeq: UInt32 = 0
    private var isMuted: Bool
    private var isAecEnabled: Bool
    private var forceDefaultSessionMode: Bool = false
    private var useNodeVoiceProcessing: Bool
    private var isSpeakerOn: Bool
    private var lastConfiguredSpeakerOn: Bool? = nil
    private var lastSpeakerChangeAt: CFAbsoluteTime = 0
    private var lastGraphRebuildAt: CFAbsoluteTime = 0
    private var speakerRequestId: UInt64 = 0
    private var isEngineRunningFlag: Bool = false
    private var micTapRetryScheduled: Bool = false
    private var configChangeDebounceWork: DispatchWorkItem?
    private var running = false
    private var sourceAttached = false
    private var micTapInstalled = false
    private var installedMicSampleRate: Double = 0
    private var installedMicChannels: UInt32 = 0
    private var firstPacketReported = false
    private var lastRxPacketAt: CFAbsoluteTime = 0
    private var txMicCallbacks: Int = 0
    private var txNonZeroBuffers: Int = 0
    private var micHealthAttempts: Int = 0
    private var silentMicWarningSent: Bool = false
    private var micHealthTimer: DispatchSourceTimer?
    private var txResidualBuffer = Data()
    private var observers: [NSObjectProtocol] = []
    private let stateLock = UnfairLock()
    private let audioQueue = DispatchQueue(label: "com.trrn.relay.audio", qos: .userInteractive)
    private let txQueue = DispatchQueue(label: "com.trrn.relay.audio.tx", qos: .userInteractive)
    private let onFirstPacketReceived: (() -> Void)?
    private let onAudioWarning: ((String) -> Void)?
    private let onForceDefaultModeFallback: (() -> Void)?

    var isReceivingPackets: Bool {
        stateLock.lock()
        let ok = firstPacketReported && (lastRxPacketAt > 0 && (CFAbsoluteTimeGetCurrent() - lastRxPacketAt) < 5.0)
        stateLock.unlock()
        return ok
    }

    init(
        hostIp: String,
        port: UInt16,
        sessionToken: String,
        speakerOn: Bool,
        muted: Bool,
        aecEnabled: Bool,
        micBoostEnabled: Bool = true,
        onFirstPacketReceived: (() -> Void)? = nil,
        onAudioWarning: ((String) -> Void)? = nil,
        onForceDefaultModeFallback: (() -> Void)? = nil
    ) {
        Self.sessionGenLock.lock()
        Self.activeSessionGeneration &+= 1
        self.sessionGeneration = Self.activeSessionGeneration
        Self.sessionGenLock.unlock()

        self.hostIp = hostIp
        self.port = port
        self.connection = Self.makeConnection(hostIp: hostIp, port: port, bindLocalPort: true)
        self.cipher = UdpAudioCipher(
            authToken: sessionToken,
            sendDirection: .terminalToGateway,
            recvDirection: .gatewayToTerminal
        )
        self.isMuted = muted
        self.isAecEnabled = aecEnabled
        self.useNodeVoiceProcessing = false
        self.isSpeakerOn = speakerOn
        self.onFirstPacketReceived = onFirstPacketReceived
        self.onAudioWarning = onAudioWarning
        self.onForceDefaultModeFallback = onForceDefaultModeFallback
        self.micResampler.setBoostEnabled(micBoostEnabled)
        let cipherRef = self.cipher
        self.jitterBuffer.onAdaptiveCodecHint = { bitrateBps, lossPct, complexity in
            cipherRef.updateAdaptiveOpus(bitrateBps: bitrateBps, packetLossPercent: lossPct, complexity: complexity)
        }
    }

    private static func makeConnection(hostIp: String, port: UInt16, bindLocalPort: Bool) -> NWConnection {
        let params = NWParameters.udp
        params.allowLocalEndpointReuse = true
        // Prioritize Wi-Fi WMM AC_VO voice queue for lowest call latency
        params.serviceClass = .interactiveVoice
        if bindLocalPort, let nwPort = NWEndpoint.Port(rawValue: port) {
            // Bind to 47804 so Android's pre-seeded UDP audio delivers immediately
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: NWEndpoint.Host.ipv4(IPv4Address.any), port: nwPort)
        }
        return NWConnection(
            host: NWEndpoint.Host(hostIp),
            port: NWEndpoint.Port(rawValue: port) ?? .any,
            using: params
        )
    }

    func setMuted(_ muted: Bool) {
        stateLock.lock()
        self.isMuted = muted
        stateLock.unlock()
    }

    func setAecEnabled(_ enabled: Bool) {
        stateLock.lock()
        let changed = (self.isAecEnabled != enabled)
        self.isAecEnabled = enabled
        self.useNodeVoiceProcessing = false
        let active = self.running
        let speaker = self.isSpeakerOn
        stateLock.unlock()
        if active && changed {
            audioQueue.async { [weak self] in
                self?.configureAudioSession(speakerOn: speaker, forceCategoryUpdate: true)
            }
        }
    }

    func setMicBoostEnabled(_ enabled: Bool) {
        micResampler.setBoostEnabled(enabled)
    }

    private static func hasExternalOutput(_ session: AVAudioSession) -> Bool {
        session.currentRoute.outputs.contains {
            $0.portType == .bluetoothA2DP ||
            $0.portType == .bluetoothHFP ||
            $0.portType == .bluetoothLE ||
            $0.portType == .headphones ||
            $0.portType == .usbAudio
        }
    }

    private static func hasExternalInput(_ session: AVAudioSession) -> Bool {
        session.currentRoute.inputs.contains {
            $0.portType == .bluetoothHFP ||
            $0.portType == .bluetoothLE ||
            $0.portType == .headsetMic ||
            $0.portType == .usbAudio
        }
    }

    private func ensurePreferredMicInput(_ session: AVAudioSession) {
        guard !Self.hasExternalOutput(session) && !Self.hasExternalInput(session) else { return }
        if session.currentRoute.inputs.isEmpty || session.preferredInput?.portType != .builtInMic {
            if let builtInMic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try? session.setPreferredInput(builtInMic)
            }
        }
    }

    func setSpeaker(_ speakerOn: Bool) {
        stateLock.lock()
        self.isSpeakerOn = speakerOn
        self.lastConfiguredSpeakerOn = speakerOn
        self.lastSpeakerChangeAt = CFAbsoluteTimeGetCurrent()
        self.speakerRequestId &+= 1
        let reqId = self.speakerRequestId
        let active = self.running
        stateLock.unlock()

        audioQueue.async { [weak self] in
            guard let self else { return }
            let session = AVAudioSession.sharedInstance()
            if !Self.hasExternalOutput(session) {
                try? session.overrideOutputAudioPort(speakerOn ? .speaker : .none)
            }

            guard active else { return }
            self.attachSourceNodeIfNeeded()
            self.sourceNode?.volume = 1.0
            self.engine.mainMixerNode.outputVolume = 1.0
            if !self.engine.isRunning {
                self.engine.prepare()
                try? self.engine.start()
                self.setEngineRunningFlag(self.engine.isRunning)
            }

            // Soft check: confirm speaker override stuck and engine is still running without resetting the audio graph.
            self.audioQueue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                self.verifySpeakerAndRenderHealth(reqId: reqId)
            }
        }
    }

    private func verifySpeakerAndRenderHealth(reqId: UInt64) {
        stateLock.lock()
        let isLatest = (speakerRequestId == reqId)
        let stillActive = running
        let desired = isSpeakerOn
        stateLock.unlock()
        guard isLatest, stillActive else { return }

        let session = AVAudioSession.sharedInstance()
        let onSpeaker = session.currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
        let externalOutput = Self.hasExternalOutput(session)
        if !externalOutput && (desired != onSpeaker) {
            try? session.overrideOutputAudioPort(desired ? .speaker : .none)
        }

        sourceNode?.volume = 1.0
        engine.mainMixerNode.outputVolume = 1.0
        if !engine.isRunning {
            attachSourceNodeIfNeeded()
            engine.prepare()
            try? engine.start()
            setEngineRunningFlag(engine.isRunning)
        }
        installMicTapIfReady(forceReinstall: false)
    }

    private func setEngineRunningFlag(_ value: Bool) {
        stateLock.lock()
        isEngineRunningFlag = value
        stateLock.unlock()
    }

    /// Ensures the engine and mic tap stay alive after CallKit activates audio without tearing down working streams.
    func ensureEngineRunning(speakerOn: Bool) {
        stateLock.lock()
        let active = running
        self.isSpeakerOn = speakerOn
        self.lastConfiguredSpeakerOn = speakerOn
        stateLock.unlock()
        guard active else { return }

        audioQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let stillActive = self.running
            self.stateLock.unlock()
            guard stillActive else { return }
            self.configureAudioSession(speakerOn: speakerOn, forceCategoryUpdate: false)
            self.attachSourceNodeIfNeeded()
            self.sourceNode?.volume = 1.0
            self.engine.mainMixerNode.outputVolume = 1.0
            if !self.engine.isRunning {
                self.engine.prepare()
                try? self.engine.start()
                self.setEngineRunningFlag(self.engine.isRunning)
            }
            self.installMicTapIfReady(forceReinstall: false)
            self.sendSilenceKick()
        }
    }

    /// Re-initializes the full-duplex input/output graph once CallKit finishes activating the
    /// AVAudioSession if the pre-CallKit mic tap has not yet delivered live non-zero audio.
    func handleCallKitAudioSessionActivated(speakerOn: Bool) {
        stateLock.lock()
        let active = running
        let nonZero = txNonZeroBuffers
        let callbacks = txMicCallbacks
        let mutedNow = isMuted
        self.isSpeakerOn = speakerOn
        self.lastConfiguredSpeakerOn = speakerOn
        stateLock.unlock()
        guard active else { return }

        audioQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let stillActive = self.running
            self.stateLock.unlock()
            guard stillActive else { return }

            let session = AVAudioSession.sharedInstance()
            self.configureAudioSession(speakerOn: speakerOn, forceCategoryUpdate: true)
            let curOut = self.engine.inputNode.outputFormat(forBus: 0)
            let formatChanged = curOut.sampleRate != self.installedMicSampleRate || curOut.channelCount != self.installedMicChannels
            let needsRebuild = !self.engine.isRunning ||
                !self.micTapInstalled ||
                formatChanged ||
                (!mutedNow && (callbacks == 0 || nonZero == 0)) ||
                session.currentRoute.inputs.isEmpty

            if needsRebuild {
                self.rebuildAudioGraphAndStart(speakerOn: speakerOn, configureSession: true)
            } else {
                self.sourceNode?.volume = 1.0
                self.engine.mainMixerNode.outputVolume = 1.0
                self.ensurePreferredMicInput(session)
            }
            self.sendSilenceKick()
        }
    }

    func start() {
        stateLock.lock()
        if running {
            stateLock.unlock()
            return
        }
        running = true
        firstPacketReported = false
        txMicCallbacks = 0
        txNonZeroBuffers = 0
        micHealthAttempts = 0
        silentMicWarningSent = false
        forceDefaultSessionMode = false
        txResidualBuffer.removeAll(keepingCapacity: false)
        let speaker = isSpeakerOn
        stateLock.unlock()

        jitterBuffer.reset()
        micResampler.reset()
        registerAudioObservers()
        startConnection()

        audioQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let stillActive = self.running
            self.stateLock.unlock()
            guard stillActive else { return }

            self.configureAudioSession(speakerOn: speaker, forceCategoryUpdate: true)
            self.attachSourceNodeIfNeeded()
            // Critical on iOS: access and tap inputNode BEFORE prepare()/start() so AVAudioEngine
            // initializes RemoteIO / VoiceProcessingIO in full-duplex input+output mode.
            self.installMicTapIfReady(forceReinstall: true, startEngineIfNeeded: false)
            self.engine.prepare()
            try? self.engine.start()
            self.setEngineRunningFlag(self.engine.isRunning)
            let session = AVAudioSession.sharedInstance()
            self.ensurePreferredMicInput(session)
            if !Self.hasExternalOutput(session) {
                try? session.overrideOutputAudioPort(speaker ? .speaker : .none)
            }
            // Retry tap once after start only if pre-start format was unavailable (e.g., before CallKit activation).
            if !self.micTapInstalled {
                self.installMicTapIfReady(forceReinstall: true, startEngineIfNeeded: false)
            }
            self.receiveNextPacket()

            self.sendSilenceKick()
            self.audioQueue.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.sendSilenceKick()
            }
            self.audioQueue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.sendSilenceKick()
            }

            self.startMicHealthWatchdog()
        }
    }

    private func attachSourceNodeIfNeeded() {
        stateLock.lock()
        let alreadyAttached = sourceAttached
        stateLock.unlock()
        if alreadyAttached, let existing = sourceNode {
            existing.volume = 1.0
            engine.mainMixerNode.outputVolume = 1.0
            return
        }

        let jb = self.jitterBuffer
        let node = AVAudioSourceNode(format: playbackFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let ablPointer = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard !ablPointer.isEmpty,
                  let dst = ablPointer[0].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            let count = Int(frameCount)
            jb.render(into: dst, frameCount: count)
            if ablPointer.count > 1 {
                let byteCount = count * MemoryLayout<Float>.size
                for idx in 1..<ablPointer.count {
                    if let extraDst = ablPointer[idx].mData {
                        memcpy(extraDst, dst, byteCount)
                    }
                }
            }
            return noErr
        }
        self.sourceNode = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: playbackFormat)
        // Explicit mainMixerNode -> outputNode connection ensures format adapts cleanly across receiver/speaker HAL switches.
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
        node.volume = 1.0
        engine.mainMixerNode.outputVolume = 1.0

        stateLock.lock()
        sourceAttached = true
        stateLock.unlock()
    }

    private func rebuildAudioGraphAndStart(speakerOn: Bool, configureSession: Bool) {
        stateLock.lock()
        let active = running
        stateLock.unlock()
        guard active else { return }

        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning {
            engine.stop()
        }
        if let oldNode = sourceNode {
            engine.detach(oldNode)
            sourceNode = nil
        }
        engine.reset()

        stateLock.lock()
        sourceAttached = false
        micTapInstalled = false
        isEngineRunningFlag = false
        lastGraphRebuildAt = CFAbsoluteTimeGetCurrent()
        stateLock.unlock()

        if configureSession {
            configureAudioSession(speakerOn: speakerOn)
        } else {
            let session = AVAudioSession.sharedInstance()
            if !Self.hasExternalOutput(session) {
                try? session.overrideOutputAudioPort(speakerOn ? .speaker : .none)
            }
        }

        attachSourceNodeIfNeeded()
        // Install mic tap BEFORE prepare()/start() so the rebuilt engine comes up full-duplex.
        installMicTapIfReady(forceReinstall: true, startEngineIfNeeded: false)
        sourceNode?.volume = 1.0
        engine.mainMixerNode.outputVolume = 1.0
        engine.prepare()
        try? engine.start()
        setEngineRunningFlag(engine.isRunning)

        let session = AVAudioSession.sharedInstance()
        ensurePreferredMicInput(session)
        if !Self.hasExternalOutput(session) {
            try? session.overrideOutputAudioPort(speakerOn ? .speaker : .none)
        }
        if !micTapInstalled {
            installMicTapIfReady(forceReinstall: true, startEngineIfNeeded: false)
        }
    }

    private func registerAudioObservers() {
        removeAudioObservers()
        let nc = NotificationCenter.default
        let configObs = nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // Avoid tearing down working audio graphs on harmless speaker/receiver overrides; only restart if stopped or format changed.
            self?.scheduleEngineOrRouteRecovery(rebuildGraph: false, reinstallMic: true, applySession: false)
        }
        let routeObs = nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = rawReason.flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            if reason == .override || reason == .categoryChange || reason == .noSuitableRouteForCategory {
                // Keep live engine untouched on port override notifications.
                return
            }
            let shouldReinstallMic = (
                reason == .newDeviceAvailable ||
                reason == .oldDeviceUnavailable ||
                reason == .routeConfigurationChange ||
                reason == .wakeFromSleep
            )
            if shouldReinstallMic {
                self.scheduleEngineOrRouteRecovery(rebuildGraph: false, reinstallMic: true, applySession: false)
            }
        }
        let interruptObs = nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let typeVal = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal),
                  type == .ended else { return }
            self.scheduleEngineOrRouteRecovery(rebuildGraph: true, reinstallMic: true, applySession: true)
        }
        observers = [configObs, routeObs, interruptObs]
    }

    private func removeAudioObservers() {
        let nc = NotificationCenter.default
        for obs in observers {
            nc.removeObserver(obs)
        }
        observers.removeAll()
        stateLock.lock()
        let pending = configChangeDebounceWork
        configChangeDebounceWork = nil
        stateLock.unlock()
        pending?.cancel()
    }

    private func scheduleEngineOrRouteRecovery(rebuildGraph: Bool, reinstallMic: Bool, applySession: Bool) {
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let active = self.running
            let prev = self.configChangeDebounceWork
            self.stateLock.unlock()
            prev?.cancel()
            guard active else { return }
            let work = DispatchWorkItem { [weak self] in
                self?.handleEngineOrRouteChanged(rebuildGraph: rebuildGraph, reinstallMic: reinstallMic, applySession: applySession)
            }
            self.stateLock.lock()
            self.configChangeDebounceWork = work
            self.stateLock.unlock()
            self.audioQueue.asyncAfter(deadline: .now() + 0.14, execute: work)
        }
    }

    private func handleEngineOrRouteChanged(rebuildGraph: Bool, reinstallMic: Bool, applySession: Bool) {
        stateLock.lock()
        let active = self.running
        let speaker = self.isSpeakerOn
        let hasAttachedSource = self.sourceAttached
        let sinceRebuild = CFAbsoluteTimeGetCurrent() - self.lastGraphRebuildAt
        self.stateLock.unlock()
        guard active else { return }

        if applySession {
            configureAudioSession(speakerOn: speaker, forceCategoryUpdate: true)
        } else {
            let session = AVAudioSession.sharedInstance()
            if !Self.hasExternalOutput(session) {
                let onSpeaker = session.currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
                if onSpeaker != speaker {
                    try? session.overrideOutputAudioPort(speaker ? .speaker : .none)
                }
            }
        }

        let recentlyRebuiltAndRunning = (sinceRebuild < 1.0) && hasAttachedSource && engine.isRunning
        if (rebuildGraph && !recentlyRebuiltAndRunning) || !hasAttachedSource {
            rebuildAudioGraphAndStart(speakerOn: speaker, configureSession: applySession)
            return
        }

        sourceNode?.volume = 1.0
        engine.mainMixerNode.outputVolume = 1.0
        if !engine.isRunning {
            engine.prepare()
            try? engine.start()
            setEngineRunningFlag(engine.isRunning)
        }
        if reinstallMic {
            let curOut = engine.inputNode.outputFormat(forBus: 0)
            let formatChanged = curOut.sampleRate != installedMicSampleRate || curOut.channelCount != installedMicChannels
            installMicTapIfReady(forceReinstall: formatChanged || !micTapInstalled)
        }
    }

    private func startMicHealthWatchdog() {
        micHealthTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: audioQueue)
        timer.schedule(deadline: .now() + 1.5, repeating: 2.0)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let active = self.running
            let muted = self.isMuted
            let callbacks = self.txMicCallbacks
            let nonZero = self.txNonZeroBuffers
            let speaker = self.isSpeakerOn
            let aecConfigured = self.isAecEnabled
            let alreadyForcedDefault = self.forceDefaultSessionMode
            var currentAttempt = 0
            if active && !muted && (callbacks == 0 || nonZero == 0) {
                self.micHealthAttempts += 1
                currentAttempt = self.micHealthAttempts
            }
            self.stateLock.unlock()

            guard active else {
                self.micHealthTimer?.cancel()
                self.micHealthTimer = nil
                return
            }
            if nonZero > 0 || muted {
                return
            }
            if ActorClient.isMicPermissionDenied() {
                self.onAudioWarning?("Allow Microphone in iPhone Settings to send voice.")
                return
            }

            let session = AVAudioSession.sharedInstance()
            // Escalate recovery for BOTH dead tap (callbacks == 0) AND blocked/silent mic (callbacks > 0, nonZero == 0).
            if currentAttempt == 1 {
                self.configureAudioSession(speakerOn: speaker, forceCategoryUpdate: true)
                self.ensurePreferredMicInput(session)
                if !self.engine.isRunning {
                    self.rebuildAudioGraphAndStart(speakerOn: speaker, configureSession: true)
                } else if callbacks == 0 || !self.micTapInstalled {
                    self.installMicTapIfReady(forceReinstall: true, startEngineIfNeeded: true)
                } else if #available(iOS 17.0, *), self.engine.inputNode.isVoiceProcessingEnabled {
                    self.engine.inputNode.isVoiceProcessingInputMuted = false
                }
                self.sendSilenceKick()
            } else if currentAttempt == 2 {
                // Rebuild full-duplex graph with inputNode tapped BEFORE engine.start().
                self.rebuildAudioGraphAndStart(speakerOn: speaker, configureSession: true)
                self.sendSilenceKick()
            } else if currentAttempt == 3 && aecConfigured && !alreadyForcedDefault {
                // On some iOS versions / CallKit transitions, .voiceChat VoiceProcessingIO locks the mic to zeros.
                // Automatically fall back to .default mode so the built-in mic delivers real speech immediately.
                self.stateLock.lock()
                self.forceDefaultSessionMode = true
                self.stateLock.unlock()
                self.onForceDefaultModeFallback?()
                self.rebuildAudioGraphAndStart(speakerOn: speaker, configureSession: true)
                self.sendSilenceKick()
            } else if currentAttempt == 4 || (currentAttempt > 4 && currentAttempt % 4 == 0) {
                if !self.engine.isRunning || callbacks == 0 || !self.micTapInstalled {
                    self.rebuildAudioGraphAndStart(speakerOn: speaker, configureSession: true)
                    self.sendSilenceKick()
                }
                self.stateLock.lock()
                let shouldWarn = !self.silentMicWarningSent
                if shouldWarn { self.silentMicWarningSent = true }
                self.stateLock.unlock()
                if shouldWarn && callbacks > 0 && nonZero == 0 {
                    self.onAudioWarning?("iPhone mic is sending silence — check Mic permission or Mute/Unmute.")
                }
            }
        }
        self.micHealthTimer = timer
        timer.resume()
    }

    private func restartEngineWithoutNodeVoiceProcessing(speakerOn: Bool) {
        micResampler.reset()
        rebuildAudioGraphAndStart(speakerOn: speakerOn, configureSession: true)
    }

    private func fallbackToUnboundConnectionIfNeeded(expectedConn: NWConnection) {
        stateLock.lock()
        let shouldFallback = running && usedBoundPort && !connectionReady && (connection === expectedConn)
        var newConn: NWConnection? = nil
        if shouldFallback {
            usedBoundPort = false
            receivingOnConnId = 0
            connectionAttemptId &+= 1
            newConn = Self.makeConnection(hostIp: hostIp, port: port, bindLocalPort: false)
            self.connection = newConn!
        }
        stateLock.unlock()

        if let newConn {
            expectedConn.cancel()
            attachAndStartConnection(newConn)
            receiveNextPacket()
        }
    }

    private func startConnection() {
        stateLock.lock()
        connectionReady = false
        receivingOnConnId = 0
        let conn = connection
        stateLock.unlock()
        attachAndStartConnection(conn)

        // If bound local port 47804 stalls in .waiting/.preparing past 0.45s, switch to an ephemeral port automatically
        audioQueue.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.fallbackToUnboundConnectionIfNeeded(expectedConn: conn)
        }
    }

    private func attachAndStartConnection(_ conn: NWConnection) {
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.stateLock.lock()
                let isCurrent = self.running && (self.connection === conn)
                if isCurrent {
                    self.connectionReady = true
                }
                self.stateLock.unlock()
                if isCurrent {
                    self.sendSilenceKick()
                    self.receiveNextPacket()
                }
            case .waiting, .failed:
                self.fallbackToUnboundConnectionIfNeeded(expectedConn: conn)
            default:
                break
            }
        }
        conn.start(queue: .global(qos: .userInteractive))
    }

    private func installMicTapIfReady(forceReinstall: Bool, startEngineIfNeeded: Bool = true) {
        guard ActorClient.isMicPermissionGranted() else {
            if ActorClient.isMicPermissionDenied() {
                onAudioWarning?("Allow Microphone in iPhone Settings to send voice.")
            }
            return
        }

        stateLock.lock()
        let active = running
        let alreadyInstalled = micTapInstalled
        stateLock.unlock()
        guard active else { return }
        if alreadyInstalled && !forceReinstall { return }

        let session = AVAudioSession.sharedInstance()
        ensurePreferredMicInput(session)
        guard session.isInputAvailable else {
            stateLock.lock()
            micTapInstalled = false
            let shouldSchedule = !micTapRetryScheduled
            if shouldSchedule { micTapRetryScheduled = true }
            stateLock.unlock()
            if shouldSchedule {
                audioQueue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self else { return }
                    self.stateLock.lock()
                    self.micTapRetryScheduled = false
                    let stillActive = self.running
                    let speaker = self.isSpeakerOn
                    self.stateLock.unlock()
                    if stillActive {
                        self.configureAudioSession(speakerOn: speaker, forceCategoryUpdate: true)
                        self.installMicTapIfReady(forceReinstall: true, startEngineIfNeeded: true)
                    }
                }
            }
            return
        }

        let input = engine.inputNode
        if #available(iOS 17.0, *), input.isVoiceProcessingEnabled {
            input.isVoiceProcessingInputMuted = false
        }
        let inFormat = input.inputFormat(forBus: 0)
        let outFormat = input.outputFormat(forBus: 0)
        let formatsValid = inFormat.sampleRate > 0 && inFormat.channelCount > 0 &&
            outFormat.sampleRate > 0 && outFormat.channelCount > 0
        guard formatsValid else {
            stateLock.lock()
            micTapInstalled = false
            let shouldSchedule = !micTapRetryScheduled
            if shouldSchedule { micTapRetryScheduled = true }
            stateLock.unlock()
            if shouldSchedule {
                audioQueue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self else { return }
                    self.stateLock.lock()
                    self.micTapRetryScheduled = false
                    let stillActive = self.running
                    self.stateLock.unlock()
                    if stillActive {
                        self.installMicTapIfReady(forceReinstall: true, startEngineIfNeeded: true)
                    }
                }
            }
            return
        }

        input.removeTap(onBus: 0)
        micResampler.reset()
        installedMicSampleRate = outFormat.sampleRate
        installedMicChannels = outFormat.channelCount
        stateLock.lock()
        micTapInstalled = true
        stateLock.unlock()

        // Match ~20 ms buffer size to the active sample rate and pass format: nil so CoreAudio
        // always matches inputNode's real hardware format across CallKit / route transitions.
        let tapFrames = AVAudioFrameCount(max(256.0, outFormat.sampleRate * 0.02))
        input.installTap(onBus: 0, bufferSize: tapFrames, format: nil) { [weak self] buffer, _ in
            guard let self else { return }
            self.stateLock.lock()
            let shouldSend = self.running && !self.isMuted
            if self.running {
                self.txMicCallbacks &+= 1
            }
            self.stateLock.unlock()
            guard shouldSend else { return }
            if let result = self.micResampler.convertTo16kHzInt16Data(buffer) {
                if result.peakAbs > 0.0002 {
                    self.stateLock.lock()
                    self.txNonZeroBuffers &+= 1
                    self.stateLock.unlock()
                }
                self.sendPcmData(result.data)
            }
        }

        if startEngineIfNeeded && !engine.isRunning {
            engine.prepare()
            try? engine.start()
            setEngineRunningFlag(engine.isRunning)
        }
    }

    private func sendSilenceKick() {
        stateLock.lock()
        let active = running
        stateLock.unlock()
        guard active else { return }
        let silence = Data(repeating: 0, count: ActorConstants.pcmBytesPerFrame)
        sendPcmData(silence)
    }

    func stop() {
        stateLock.lock()
        if !running {
            stateLock.unlock()
            return
        }
        running = false
        micTapInstalled = false
        sourceAttached = false
        lastConfiguredSpeakerOn = nil
        txResidualBuffer.removeAll(keepingCapacity: false)
        let activeConn = connection
        stateLock.unlock()

        removeAudioObservers()
        activeConn.cancel()
        setEngineRunningFlag(false)
        let myGeneration = self.sessionGeneration
        audioQueue.async { [weak self] in
            guard let self else { return }
            self.micHealthTimer?.cancel()
            self.micHealthTimer = nil
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
            self.setEngineRunningFlag(false)
            if let node = self.sourceNode {
                self.engine.detach(node)
                self.sourceNode = nil
            }
            self.jitterBuffer.reset()
            self.micResampler.reset()
            Self.sessionGenLock.lock()
            let isCurrentOwner = (Self.activeSessionGeneration == myGeneration)
            Self.sessionGenLock.unlock()
            if isCurrentOwner {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private func sendPcmData(_ data: Data) {
        var chunksToSend: [(UInt32, Data)] = []
        stateLock.lock()
        let activeConn = connection
        txResidualBuffer.append(data)
        while txResidualBuffer.count >= ActorConstants.pcmBytesPerFrame {
            let chunk = txResidualBuffer.prefix(ActorConstants.pcmBytesPerFrame)
            chunksToSend.append((txSeq &+ 1, Data(chunk)))
            txSeq &+= 1
            txResidualBuffer.removeFirst(ActorConstants.pcmBytesPerFrame)
        }
        stateLock.unlock()

        // Offload Opus encode + AES-GCM + NWConnection.send onto dedicated serial txQueue
        // so the real-time CoreAudio mic tap never stalls during simultaneous double-talk bursts.
        let ts = UInt32(truncatingIfNeeded: UInt64(Date().timeIntervalSince1970 * 1000))
        txQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let stillRunning = self.running && self.connection === activeConn
            self.stateLock.unlock()
            guard stillRunning else { return }
            for (seq, chunk) in chunksToSend {
                if let packet = self.cipher.encryptFrame(pcmPayload: chunk, sequence: seq, timestampMs: ts) {
                    activeConn.send(content: packet, completion: .contentProcessed { _ in })
                }
            }
        }
    }

    private func receiveNextPacket(allowDuplicateOnSameConn: Bool = false) {
        stateLock.lock()
        let active = running
        let activeConn = connection
        let connId = connectionAttemptId
        if !allowDuplicateOnSameConn && receivingOnConnId == connId {
            stateLock.unlock()
            return
        }
        receivingOnConnId = connId
        stateLock.unlock()
        guard active else { return }
        activeConn.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            self.stateLock.lock()
            let stillActive = self.running && self.connection === activeConn
            self.stateLock.unlock()
            guard stillActive else { return }
            if let data, let rawFrame = self.cipher.decryptRawFrame(data) {
                var reportFirst = false
                self.stateLock.lock()
                self.lastRxPacketAt = CFAbsoluteTimeGetCurrent()
                if !self.firstPacketReported {
                    self.firstPacketReported = true
                    reportFirst = true
                }
                self.stateLock.unlock()
                if reportFirst {
                    self.onFirstPacketReceived?()
                }
                self.jitterBuffer.pushRaw(
                    seq: rawFrame.sequence,
                    flags: rawFrame.flags,
                    payload: rawFrame.payload,
                    decodeProvider: { [weak self] flags, payload in
                        self?.cipher.decodeRawFrame(flags: flags, payload: payload)
                    },
                    fecProvider: { [weak self] flags, payload in
                        self?.cipher.decodeFecFrame(flags: flags, payload: payload)
                    },
                    concealProvider: { [weak self] in
                        self?.cipher.concealFrame()
                    }
                )
            }
            if error != nil {
                self.audioQueue.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                    self?.receiveNextPacket(allowDuplicateOnSameConn: true)
                }
            } else {
                self.receiveNextPacket(allowDuplicateOnSameConn: true)
            }
        }
    }

    private func configureAudioSession(speakerOn: Bool, forceCategoryUpdate: Bool = false) {
        let session = AVAudioSession.sharedInstance()
        stateLock.lock()
        let aec = isAecEnabled && !forceDefaultSessionMode
        self.lastSpeakerChangeAt = CFAbsoluteTimeGetCurrent()
        self.lastConfiguredSpeakerOn = speakerOn
        stateLock.unlock()

        // Ensure AVAudioSession stays active even if CallKit pre-populated category/mode before didActivate
        let desiredMode: AVAudioSession.Mode = aec ? .voiceChat : .default
        let options: AVAudioSession.CategoryOptions = [.allowBluetooth]
        if forceCategoryUpdate || session.category != .playAndRecord || session.mode != desiredMode {
            do {
                try session.setCategory(.playAndRecord, mode: desiredMode, options: options)
            } catch {
                try? session.setCategory(.playAndRecord, mode: .default, options: options)
            }
        }
        if forceCategoryUpdate || !engine.isRunning || session.category != .playAndRecord || session.mode != desiredMode || !session.isInputAvailable {
            try? session.setPreferredIOBufferDuration(0.01)
            try? session.setActive(true)
        }
        ensurePreferredMicInput(session)
        if !Self.hasExternalOutput(session) {
            try? session.overrideOutputAudioPort(speakerOn ? .speaker : .none)
        }
        sourceNode?.volume = 1.0
        engine.mainMixerNode.outputVolume = 1.0
    }
}
