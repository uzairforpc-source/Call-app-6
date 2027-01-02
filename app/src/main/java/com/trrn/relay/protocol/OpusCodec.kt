package com.trrn.relay.protocol

import io.github.jaredmdobson.concentus.OpusApplication
import io.github.jaredmdobson.concentus.OpusDecoder
import io.github.jaredmdobson.concentus.OpusEncoder
import io.github.jaredmdobson.concentus.OpusSignal

/**
 * Pure adaptive bitrate & in-band FEC controller driven by live RX packet-loss and jitter.
 * Keeps speech crisp (up to 36 kbps) on a clean link and shifts down to 20 kbps + 35% FEC
 * when Wi-Fi loss spikes, with hysteresis so the encoder never thrashes.
 */
data class AdaptiveOpusTarget(
    val bitrateBps: Int,
    val packetLossPercent: Int,
    val complexity: Int
)

class AdaptiveOpusController(
    private val minUpdateIntervalMs: Long = 1_000L
) {
    private var receivedInWindow: Int = 0
    private var lostInWindow: Int = 0
    private var windowStartMs: Long = 0L
    private var lastUpdateMs: Long = 0L
    private var smoothedLossPct: Double = 0.0
    var currentTarget: AdaptiveOpusTarget = DEFAULT_TARGET
        private set

    fun reset() {
        receivedInWindow = 0
        lostInWindow = 0
        windowStartMs = 0L
        lastUpdateMs = 0L
        smoothedLossPct = 0.0
        currentTarget = DEFAULT_TARGET
    }

    /**
     * Records received/lost packet counts and returns a new [AdaptiveOpusTarget] only when
     * the encoder should be reconfigured.
     */
    fun recordWindow(
        received: Int,
        lost: Int,
        smoothedJitterMs: Double,
        nowMs: Long
    ): AdaptiveOpusTarget? {
        if (windowStartMs == 0L) {
            windowStartMs = nowMs
        }
        receivedInWindow += received.coerceAtLeast(0)
        lostInWindow += lost.coerceAtLeast(0)

        val total = receivedInWindow + lostInWindow
        val elapsedMs = nowMs - windowStartMs
        if (total < 12 || elapsedMs < 500L) return null
        if (total < 40 && elapsedMs < minUpdateIntervalMs) return null

        val instLossPct = (lostInWindow.toDouble() / total.toDouble()) * 100.0
        val prevLossPct = smoothedLossPct
        val alpha = if (instLossPct > prevLossPct) 0.50 else 0.25
        smoothedLossPct = (prevLossPct + alpha * (instLossPct - prevLossPct)).coerceIn(0.0, 45.0)
        val worseningFast = instLossPct - prevLossPct >= 6.0 && total >= 16

        receivedInWindow = 0
        lostInWindow = 0
        windowStartMs = nowMs

        val next = selectTarget(smoothedLossPct, smoothedJitterMs)
        val elapsedSinceUpdate = nowMs - lastUpdateMs
        if (next == currentTarget) return null
        if (lastUpdateMs > 0L && elapsedSinceUpdate < minUpdateIntervalMs && !worseningFast) {
            return null
        }

        currentTarget = next
        lastUpdateMs = nowMs
        return next
    }

    companion object {
        val DEFAULT_TARGET = AdaptiveOpusTarget(bitrateBps = 28_000, packetLossPercent = 20, complexity = 5)

        fun selectTarget(lossPct: Double, jitterMs: Double): AdaptiveOpusTarget = when {
            lossPct >= 20.0 -> AdaptiveOpusTarget(bitrateBps = 20_000, packetLossPercent = 35, complexity = 4)
            lossPct >= 12.0 -> AdaptiveOpusTarget(bitrateBps = 22_000, packetLossPercent = 28, complexity = 5)
            lossPct >= 6.0  -> AdaptiveOpusTarget(bitrateBps = 26_000, packetLossPercent = 20, complexity = 5)
            lossPct >= 2.0 || jitterMs >= 16.0 ->
                AdaptiveOpusTarget(bitrateBps = 30_000, packetLossPercent = 12, complexity = 5)
            jitterMs < 8.0  -> AdaptiveOpusTarget(bitrateBps = 36_000, packetLossPercent = 5, complexity = 5)
            else            -> AdaptiveOpusTarget(bitrateBps = 32_000, packetLossPercent = 8, complexity = 5)
        }
    }
}

/**
 * Thread-safe RFC 6716 Opus wideband VoIP codec (16 kHz, mono, 20 ms / 320 samples).
 * Prefers native C libopus (libtrrn_opus.so) for minimal CPU & zero-GC double-talk encoding,
 * and falls back transparently to pure-Java Concentus on JVM unit tests or missing ABIs.
 * Separate encoder and decoder locks keep full-duplex TX and RX contention-free.
 */
class OpusCodec(
    private val sampleRateHz: Int = TrrnConstants.SAMPLE_RATE_HZ,
    private val channels: Int = TrrnConstants.CHANNELS,
    private val frameSamples: Int = TrrnConstants.SAMPLES_PER_FRAME,
    private val bitrateBps: Int = DEFAULT_BITRATE_BPS
) {
    private val encLock = Any()
    private val decLock = Any()

    private val useNative: Boolean = NativeOpus.isLoaded
    @Volatile private var closed: Boolean = false
    private var nativeEncHandle: Long = 0L
    private var nativeDecHandle: Long = 0L
    private var encoder: OpusEncoder? = null
    private var decoder: OpusDecoder? = null

    @Volatile private var currentBitrateBps: Int = bitrateBps.coerceIn(MIN_BITRATE_BPS, MAX_BITRATE_BPS)
    @Volatile private var currentComplexity: Int = DEFAULT_COMPLEXITY
    @Volatile private var currentPacketLossPct: Int = DEFAULT_PACKET_LOSS_PCT

    private val encPcm = ShortArray(frameSamples * channels)
    private val encOut = ByteArray(MAX_PACKET_BYTES)
    private val decPcm = ShortArray(MAX_DECODE_SAMPLES * channels)
    private val decOutBytes = ByteArray(MAX_DECODE_SAMPLES * channels * 2)

    init {
        synchronized(encLock) { createEncoderLocked() }
        synchronized(decLock) { createDecoderLocked() }
    }

    fun isUsingNative(): Boolean = synchronized(encLock) { nativeEncHandle != 0L } || synchronized(decLock) { nativeDecHandle != 0L }

    private fun createEncoderLocked(): Boolean {
        if (useNative) {
            if (nativeEncHandle != 0L) {
                runCatching { NativeOpus.nativeDestroyEncoder(nativeEncHandle) }
                nativeEncHandle = 0L
            }
            val handle = runCatching {
                NativeOpus.nativeCreateEncoder(
                    sampleRateHz,
                    channels,
                    currentBitrateBps,
                    currentComplexity,
                    currentPacketLossPct
                )
            }.getOrDefault(0L)
            if (handle != 0L) {
                nativeEncHandle = handle
                encoder = null
                return true
            }
        }
        encoder = runCatching {
            OpusEncoder(sampleRateHz, channels, OpusApplication.OPUS_APPLICATION_VOIP).apply {
                setBitrate(currentBitrateBps)
                setComplexity(currentComplexity)
                setSignalType(OpusSignal.OPUS_SIGNAL_VOICE)
                setUseInbandFEC(true)
                setPacketLossPercent(currentPacketLossPct)
            }
        }.getOrNull()
        return encoder != null
    }

    private fun createDecoderLocked(): Boolean {
        if (useNative) {
            if (nativeDecHandle != 0L) {
                runCatching { NativeOpus.nativeDestroyDecoder(nativeDecHandle) }
                nativeDecHandle = 0L
            }
            val handle = runCatching {
                NativeOpus.nativeCreateDecoder(sampleRateHz, channels)
            }.getOrDefault(0L)
            if (handle != 0L) {
                nativeDecHandle = handle
                decoder = null
                return true
            }
        }
        decoder = runCatching {
            OpusDecoder(sampleRateHz, channels)
        }.getOrNull()
        return decoder != null
    }

    /**
     * Dynamically adjusts encoder bitrate, packet-loss hint (in-band FEC strength), and complexity
     * without resetting the SILK/CELT vocal-tract predictor state.
     */
    fun configureAdaptive(bitrateBps: Int, packetLossPercent: Int, complexity: Int = currentComplexity) {
        val br = bitrateBps.coerceIn(MIN_BITRATE_BPS, MAX_BITRATE_BPS)
        val loss = packetLossPercent.coerceIn(0, 45)
        val cx = complexity.coerceIn(3, 8)
        synchronized(encLock) {
            if (closed) return
            if (br == currentBitrateBps && loss == currentPacketLossPct && cx == currentComplexity) return
            val applied = if (nativeEncHandle != 0L) {
                runCatching {
                    NativeOpus.nativeConfigureEncoder(nativeEncHandle, br, cx, loss, 1) == 0
                }.getOrDefault(false)
            } else {
                encoder?.let { enc ->
                    runCatching {
                        enc.setBitrate(br)
                        enc.setComplexity(cx)
                        enc.setUseInbandFEC(true)
                        enc.setPacketLossPercent(loss)
                    }.isSuccess
                } ?: false
            }
            if (applied) {
                currentBitrateBps = br
                currentPacketLossPct = loss
                currentComplexity = cx
            }
        }
    }

    /**
     * Encodes exactly one 20 ms little-endian 16-bit PCM frame (640 bytes at 16 kHz mono).
     * Returns null on invalid length or encoder error so callers can seamlessly fall back to IMA ADPCM.
     */
    fun encode(pcmLe: ByteArray): ByteArray? {
        val expectedBytes = frameSamples * channels * 2
        if (pcmLe.size != expectedBytes) return null
        return synchronized(encLock) {
            if (closed) return@synchronized null
            if (nativeEncHandle == 0L && encoder == null) {
                if (!createEncoderLocked()) return@synchronized null
            }
            val nHandle = nativeEncHandle
            if (nHandle != 0L) {
                return@synchronized try {
                    val encodedLen = NativeOpus.nativeEncode(nHandle, pcmLe, frameSamples, channels, encOut)
                    if (encodedLen <= 0) null else encOut.copyOf(encodedLen)
                } catch (_: Throwable) {
                    null
                }
            }
            val enc = encoder ?: return@synchronized null
            try {
                val sampleCount = frameSamples * channels
                for (i in 0 until sampleCount) {
                    val lo = pcmLe[i * 2].toInt() and 0xFF
                    val hi = pcmLe[i * 2 + 1].toInt()
                    encPcm[i] = ((hi shl 8) or lo).toShort()
                }
                val encodedLen = enc.encode(encPcm, 0, frameSamples, encOut, 0, encOut.size)
                if (encodedLen <= 0) null else encOut.copyOf(encodedLen)
            } catch (_: Throwable) {
                null
            }
        }
    }

    /**
     * Decodes a single Opus packet into little-endian 16-bit PCM bytes.
     * Returns an empty ByteArray on corrupt/invalid data.
     */
    fun decode(opusPacket: ByteArray): ByteArray {
        if (opusPacket.isEmpty()) return ByteArray(0)
        return synchronized(decLock) {
            if (closed) return@synchronized ByteArray(0)
            if (nativeDecHandle == 0L && decoder == null) {
                if (!createDecoderLocked()) return@synchronized ByteArray(0)
            }
            val nHandle = nativeDecHandle
            if (nHandle != 0L) {
                return@synchronized try {
                    val outLen = NativeOpus.nativeDecode(nHandle, opusPacket, MAX_DECODE_SAMPLES, channels, 0, decOutBytes)
                    if (outLen <= 0) ByteArray(0) else decOutBytes.copyOf(outLen)
                } catch (_: Throwable) {
                    ByteArray(0)
                }
            }
            val dec = decoder ?: return@synchronized ByteArray(0)
            try {
                val decodedSamples = dec.decode(opusPacket, 0, opusPacket.size, decPcm, 0, MAX_DECODE_SAMPLES, false)
                if (decodedSamples <= 0) return@synchronized ByteArray(0)
                val totalShorts = decodedSamples * channels
                val out = ByteArray(totalShorts * 2)
                for (i in 0 until totalShorts) {
                    val s = decPcm[i].toInt()
                    out[i * 2] = (s and 0xFF).toByte()
                    out[i * 2 + 1] = ((s ushr 8) and 0xFF).toByte()
                }
                out
            } catch (_: Throwable) {
                ByteArray(0)
            }
        }
    }

    /**
     * Decodes the embedded in-band FEC frame from the next arriving Opus packet to recover
     * a single missing 20 ms voice frame cleanly before falling back to blind PLC.
     */
    fun decodeFec(opusPacket: ByteArray): ByteArray {
        if (opusPacket.isEmpty()) return ByteArray(0)
        return synchronized(decLock) {
            if (closed) return@synchronized ByteArray(0)
            if (nativeDecHandle == 0L && decoder == null) {
                if (!createDecoderLocked()) return@synchronized ByteArray(0)
            }
            val nHandle = nativeDecHandle
            if (nHandle != 0L) {
                return@synchronized try {
                    val outLen = NativeOpus.nativeDecode(nHandle, opusPacket, frameSamples, channels, 1, decOutBytes)
                    if (outLen <= 0) ByteArray(0) else decOutBytes.copyOf(outLen)
                } catch (_: Throwable) {
                    ByteArray(0)
                }
            }
            val dec = decoder ?: return@synchronized ByteArray(0)
            try {
                val decodedSamples = dec.decode(opusPacket, 0, opusPacket.size, decPcm, 0, frameSamples, true)
                if (decodedSamples <= 0) return@synchronized ByteArray(0)
                val totalShorts = decodedSamples * channels
                val out = ByteArray(totalShorts * 2)
                for (i in 0 until totalShorts) {
                    val s = decPcm[i].toInt()
                    out[i * 2] = (s and 0xFF).toByte()
                    out[i * 2 + 1] = ((s ushr 8) and 0xFF).toByte()
                }
                out
            } catch (_: Throwable) {
                ByteArray(0)
            }
        }
    }

    /**
     * Runs native Opus Packet Loss Concealment (PLC) for one missing 20 ms frame.
     */
    fun decodeLossConcealment(): ByteArray {
        return synchronized(decLock) {
            if (closed) return@synchronized ByteArray(0)
            if (nativeDecHandle == 0L && decoder == null) {
                if (!createDecoderLocked()) return@synchronized ByteArray(0)
            }
            val nHandle = nativeDecHandle
            if (nHandle != 0L) {
                return@synchronized try {
                    val outLen = NativeOpus.nativeDecode(nHandle, null, frameSamples, channels, 0, decOutBytes)
                    if (outLen <= 0) ByteArray(0) else decOutBytes.copyOf(outLen)
                } catch (_: Throwable) {
                    ByteArray(0)
                }
            }
            val dec = decoder ?: return@synchronized ByteArray(0)
            try {
                val decodedSamples = dec.decode(null, 0, 0, decPcm, 0, frameSamples, false)
                if (decodedSamples <= 0) return@synchronized ByteArray(0)
                val totalShorts = decodedSamples * channels
                val out = ByteArray(totalShorts * 2)
                for (i in 0 until totalShorts) {
                    val s = decPcm[i].toInt()
                    out[i * 2] = (s and 0xFF).toByte()
                    out[i * 2 + 1] = ((s ushr 8) and 0xFF).toByte()
                }
                out
            } catch (_: Throwable) {
                ByteArray(0)
            }
        }
    }

    fun reset() {
        synchronized(encLock) {
            if (closed) return@synchronized
            currentBitrateBps = bitrateBps.coerceIn(MIN_BITRATE_BPS, MAX_BITRATE_BPS)
            currentComplexity = DEFAULT_COMPLEXITY
            currentPacketLossPct = DEFAULT_PACKET_LOSS_PCT
            val nHandle = nativeEncHandle
            if (nHandle != 0L) {
                val ok = runCatching {
                    NativeOpus.nativeResetEncoder(nHandle, currentBitrateBps, currentComplexity, currentPacketLossPct) == 0
                }.getOrDefault(false)
                if (!ok) {
                    createEncoderLocked()
                }
            } else {
                try {
                    encoder?.let { enc ->
                        enc.resetState()
                        enc.setBitrate(currentBitrateBps)
                        enc.setComplexity(currentComplexity)
                        enc.setUseInbandFEC(true)
                        enc.setPacketLossPercent(currentPacketLossPct)
                    } ?: createEncoderLocked()
                } catch (_: Throwable) {
                    createEncoderLocked()
                }
            }
        }
        synchronized(decLock) {
            if (closed) return@synchronized
            val nHandle = nativeDecHandle
            if (nHandle != 0L) {
                val ok = runCatching {
                    NativeOpus.nativeResetDecoder(nHandle) == 0
                }.getOrDefault(false)
                if (!ok) {
                    createDecoderLocked()
                }
            } else {
                try {
                    decoder?.resetState() ?: createDecoderLocked()
                } catch (_: Throwable) {
                    createDecoderLocked()
                }
            }
        }
    }

    fun close() {
        closed = true
        synchronized(encLock) {
            if (nativeEncHandle != 0L) {
                runCatching { NativeOpus.nativeDestroyEncoder(nativeEncHandle) }
                nativeEncHandle = 0L
            }
            encoder = null
        }
        synchronized(decLock) {
            if (nativeDecHandle != 0L) {
                runCatching { NativeOpus.nativeDestroyDecoder(nativeDecHandle) }
                nativeDecHandle = 0L
            }
            decoder = null
        }
    }

    companion object {
        const val DEFAULT_BITRATE_BPS = 28_000
        const val MIN_BITRATE_BPS = 16_000
        const val MAX_BITRATE_BPS = 40_000
        const val DEFAULT_COMPLEXITY = 5
        const val DEFAULT_PACKET_LOSS_PCT = 20
        private const val MAX_PACKET_BYTES = 1275
        private const val MAX_DECODE_SAMPLES = 960 // up to 60 ms at 16 kHz
    }
}
