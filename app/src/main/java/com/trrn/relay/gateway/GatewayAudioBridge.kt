package com.trrn.relay.gateway

import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.Process
import androidx.core.content.ContextCompat
import com.trrn.relay.protocol.AdaptiveOpusController
import com.trrn.relay.protocol.AdaptiveOpusTarget
import com.trrn.relay.protocol.AudioHalStatus
import com.trrn.relay.protocol.TrrnConstants
import com.trrn.relay.protocol.VoiceBoostProcessor
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

data class AudioCapabilityReport(
    val rootBinaryPresent: Boolean,
    val hasCaptureAudioOutput: Boolean,
    val hasModifyAudioRouting: Boolean,
    val telephonyOutputDevice: AudioDeviceInfo?,
    val halStatus: AudioHalStatus,
    val diagnosticMessage: String
)

/**
 * Gateway-side cellular audio bridge with bounded jitter smoothing:
 * - Captures cellular downlink/ringback audio using VOICE_CALL with VOICE_DOWNLINK fallback.
 * - Injects Actor iPhone mic PCM into AudioDeviceInfo.TYPE_TELEPHONY using USAGE_MEDIA first
 *   (so STREAM_VOICE_CALL = 0 never multiplies uplink voice by 0.0!) with USAGE_VOICE_COMMUNICATION
 *   fallback, sets PERFORMANCE_MODE_NONE (compatible with incall_music mixPorts), forces
 *   DEVICE_OUT_TELEPHONY_TX volume index to MAX, verifies routedDevice == TYPE_TELEPHONY after
 *   playback starts so audio never leaks to the speaker, and logs exact uplink health stats.
 */
class GatewayAudioBridge(
    private val context: Context,
    private val onDiagnostic: (String) -> Unit
) {
    private val audioManager = context.getSystemService(AudioManager::class.java)
    private val running = AtomicBoolean(false)
    private var captureJob: Job? = null
    private var playbackJob: Job? = null
    private var audioRecord: AudioRecord? = null
    @Volatile private var audioTrack: AudioTrack? = null
    @Volatile private var incallMusicEnabledSet: Boolean = false
    @Volatile private var uplinkUsesVoiceStream: Boolean = false
    private data class ReorderEntry(
        val flags: Int,
        val payload: ByteArray,
        val isPreDecoded: Boolean
    )

    private val uplinkQueue = ArrayBlockingQueue<ByteArray>(12) // 240ms hard ceiling for crisp low-latency calls
    private val reorderLock = Any()
    private val reorderSlots = HashMap<Int, ReorderEntry>()
    private var hasExpectedSeq: Boolean = false
    private var expectedSeq: Int = 0
    private var lastRxArrivalNs: Long = 0L
    private var smoothedJitterMs: Double = 6.0
    @Volatile private var adaptivePrebufferFrames: Int = 2 // 2..3 frames (40..60ms)
    @Volatile private var adaptiveMaxQueueFrames: Int = 7  // 6..10 frames (120..200ms)
    @Volatile private var adaptiveReorderCap: Int = 3      // 2..4 slots (40..80ms)
    private val adaptiveOpus = AdaptiveOpusController()
    private var smoothedUplinkFill: Double = 2.0
    private var driftRate: Double = 1.0
    private var driftPhase: Double = 0.0
    private var driftPrevSample: Int = 0
    private var consecutiveWriteErrors: Int = 0
    private var dcPrevIn: Float = 0f
    private var dcPrevOut: Float = 0f
    private var lastUplinkSample: Int = 0
    @Volatile private var uplinkHadUnderrun: Boolean = false
    @Volatile var voiceBoostPercent: Int = VoiceBoostProcessor.DEFAULT_PERCENT
    private val txFrameCount = AtomicLong(0)
    private val rxFrameCount = AtomicLong(0)
    private val nonZeroTxFrames = AtomicLong(0)
    private val nonZeroRxFrames = AtomicLong(0)
    private val writtenUplinkFrames = AtomicLong(0)
    private val writeErrorCount = AtomicLong(0)
    private val consecutiveZeroFrames = AtomicLong(0)
    private val silentWarningLogged = AtomicBoolean(false)
    private val writeErrorLogged = AtomicBoolean(false)
    private val routeVerified = AtomicBoolean(false)
    private val consecutiveLeakChecks = AtomicLong(0)
    private val droppedNoTrackLogged = AtomicBoolean(false)

    fun inspectCapabilities(): AudioCapabilityReport {
        val hasCapture = ContextCompat.checkSelfPermission(
            context,
            "android.permission.CAPTURE_AUDIO_OUTPUT"
        ) == PackageManager.PERMISSION_GRANTED
        val hasRouting = ContextCompat.checkSelfPermission(
            context,
            "android.permission.MODIFY_AUDIO_ROUTING"
        ) == PackageManager.PERMISSION_GRANTED

        val rootPresent = listOf(
            "/system/bin/su",
            "/system/xbin/su",
            "/sbin/su",
            "/data/adb/magisk"
        ).any { java.io.File(it).exists() }

        val telephonySink = audioManager?.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            ?.firstOrNull { it.type == AudioDeviceInfo.TYPE_TELEPHONY }

        val status = when {
            !hasCapture || !hasRouting -> AudioHalStatus.NO_ROOT_PRIVILEGE
            telephonySink == null -> AudioHalStatus.UNSUPPORTED_TELEPHONY_SINK
            else -> AudioHalStatus.SUPPORTED
        }

        val diagnostic = when (status) {
            AudioHalStatus.SUPPORTED ->
                "HAL ready: VOICE_CALL capture permitted and TYPE_TELEPHONY sink (${telephonySink?.productName}) present."
            AudioHalStatus.UNSUPPORTED_TELEPHONY_SINK ->
                "Device HAL did not expose AudioDeviceInfo.TYPE_TELEPHONY output device. Uplink audio injection is device-dependent and unavailable on this HAL."
            AudioHalStatus.UNSUPPORTED_VOICE_CALL_SOURCE ->
                "Audio HAL rejected VOICE_CALL / VOICE_DOWNLINK capture source."
            AudioHalStatus.NO_ROOT_PRIVILEGE ->
                "Privileged permissions CAPTURE_AUDIO_OUTPUT / MODIFY_AUDIO_ROUTING not granted. Enable/update Simple Call System Power Module v3.2.1 in Magisk and reboot."
        }

        return AudioCapabilityReport(
            rootBinaryPresent = rootPresent,
            hasCaptureAudioOutput = hasCapture,
            hasModifyAudioRouting = hasRouting,
            telephonyOutputDevice = telephonySink,
            halStatus = status,
            diagnosticMessage = diagnostic
        )
    }

    @SuppressLint("MissingPermission")
    fun startBridge(
        scope: CoroutineScope,
        preferDownlinkFirst: Boolean = true,
        onCapturedPcmFrame: (ByteArray) -> Unit
    ): AudioCapabilityReport {
        stopBridge()
        val report = inspectCapabilities()
        onDiagnostic("Audio bridge capability check: ${report.halStatus} — ${report.diagnosticMessage}")

        if (report.halStatus == AudioHalStatus.NO_ROOT_PRIVILEGE) {
            return report
        }

        // 1. Setup AudioTrack routed to TYPE_TELEPHONY for low-latency uplink injection (60ms min buffer)
        val minTrackBuf = AudioTrack.getMinBufferSize(
            TrrnConstants.SAMPLE_RATE_HZ,
            AudioFormat.CHANNEL_OUT_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        ).coerceAtLeast(TrrnConstants.PCM_BYTES_PER_FRAME * 3)

        if (report.telephonyOutputDevice != null) {
            // Enable Qualcomm incall_music path (harmless no-op on MTK/Samsung)
            runCatching {
                audioManager?.setParameters("incall_music_enabled=true")
                incallMusicEnabledSet = true
            }
            // Ensure DEVICE_OUT_TELEPHONY_TX volume is MAX for both STREAM_MUSIC and STREAM_VOICE_CALL
            // without touching EARPIECE, SPEAKER, or HEADPHONE volumes.
            boostTelephonyTxDeviceVolume()

            // Try USAGE_MEDIA first so STREAM_VOICE_CALL=0 never silences iPhone mic uplink;
            // fall back to USAGE_VOICE_COMMUNICATION if this HAL requires it for Telephony Tx.
            val usageCandidates = listOf(
                AudioAttributes.USAGE_MEDIA to "USAGE_MEDIA",
                AudioAttributes.USAGE_VOICE_COMMUNICATION to "USAGE_VOICE_COMMUNICATION"
            )
            var createdTrack: AudioTrack? = null
            for ((usage, usageLabel) in usageCandidates) {
                val track = runCatching {
                    AudioTrack.Builder()
                        .setAudioAttributes(
                            AudioAttributes.Builder()
                                .setUsage(usage)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                                .build()
                        )
                        .setAudioFormat(
                            AudioFormat.Builder()
                                .setSampleRate(TrrnConstants.SAMPLE_RATE_HZ)
                                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                                .build()
                        )
                        .setBufferSizeInBytes(minTrackBuf)
                        .setTransferMode(AudioTrack.MODE_STREAM)
                        .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_NONE)
                        .build()
                }.getOrNull() ?: continue

                val routed = track.setPreferredDevice(report.telephonyOutputDevice)
                if (!routed) {
                    onDiagnostic("WARN: setPreferredDevice(TYPE_TELEPHONY) rejected $usageLabel — trying next.")
                    runCatching { track.release() }
                    continue
                }
                runCatching { track.setVolume(1.0f) }
                runCatching { track.play() }
                if (track.playState != AudioTrack.PLAYSTATE_PLAYING) {
                    onDiagnostic("WARN: AudioTrack($usageLabel) did not enter PLAYING state — trying next.")
                    runCatching { track.release() }
                    continue
                }
                // Some MediaTek HALs reset DEVICE_OUT_TELEPHONY_TX gain right after play()
                boostTelephonyTxDeviceVolume()
                // Write one zero-PCM silence frame (inaudible even on speaker) so AudioFlinger
                // settles routing to TYPE_TELEPHONY before reading routedDevice.
                val primeSilence = ByteArray(TrrnConstants.PCM_BYTES_PER_FRAME)
                runCatching { track.write(primeSilence, 0, primeSilence.size, AudioTrack.WRITE_NON_BLOCKING) }
                val immediateRoute = runCatching { track.routedDevice?.type }.getOrNull()
                if (immediateRoute == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER || immediateRoute == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE) {
                    onDiagnostic("WARN: AudioTrack($usageLabel) routed immediately to physical type=$immediateRoute — aborting candidate to block speaker burst.")
                    runCatching { track.release() }
                    continue
                }
                val musicVol = audioManager?.getStreamVolume(AudioManager.STREAM_MUSIC) ?: -1
                uplinkUsesVoiceStream = (usage == AudioAttributes.USAGE_VOICE_COMMUNICATION)
                onDiagnostic("Uplink AudioTrack ready: $usageLabel -> TYPE_TELEPHONY (id=${report.telephonyOutputDevice.id}, buf=${minTrackBuf}B, musicVol=$musicVol).")
                createdTrack = track
                break
            }
            if (createdTrack != null) {
                audioTrack = createdTrack
            } else {
                uplinkUsesVoiceStream = false
                onDiagnostic("WARN: Could not route any AudioTrack to TYPE_TELEPHONY (if AudioPolicy says 'modify phone state not allowed', install System Power Module v3.2.1 and reboot).")
            }
        } else {
            onDiagnostic("WARN: Skipping TYPE_TELEPHONY AudioTrack injection; HAL does not expose telephony output sink.")
        }

        // 2. Setup AudioRecord for VOICE_CALL -> VOICE_DOWNLINK fallback (40ms min buffer)
        val minRecBuf = AudioRecord.getMinBufferSize(
            TrrnConstants.SAMPLE_RATE_HZ,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        ).coerceAtLeast(TrrnConstants.PCM_BYTES_PER_FRAME * 2)

        val candidateSources = if (preferDownlinkFirst) {
            listOf(
                MediaRecorder.AudioSource.VOICE_DOWNLINK,
                MediaRecorder.AudioSource.VOICE_CALL
            )
        } else {
            listOf(
                MediaRecorder.AudioSource.VOICE_CALL,
                MediaRecorder.AudioSource.VOICE_DOWNLINK
            )
        }

        var initializedRecord: AudioRecord? = null
        for (source in candidateSources) {
            val rec = runCatching {
                AudioRecord(
                    source,
                    TrrnConstants.SAMPLE_RATE_HZ,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    minRecBuf
                )
            }.getOrNull()

            if (rec != null && rec.state == AudioRecord.STATE_INITIALIZED) {
                initializedRecord = rec
                onDiagnostic("AudioRecord initialized using source=$source (16kHz mono 20ms).")
                break
            } else {
                rec?.release()
                onDiagnostic("AudioRecord source=$source failed to initialize on this device HAL.")
            }
        }

        if (initializedRecord == null) {
            onDiagnostic("ERROR: Both VOICE_CALL and VOICE_DOWNLINK capture failed. Downlink audio unavailable.")
            releaseUplinkTrack()
            return report.copy(
                halStatus = AudioHalStatus.UNSUPPORTED_VOICE_CALL_SOURCE,
                diagnosticMessage = "HAL rejected VOICE_CALL and VOICE_DOWNLINK AudioRecord sources."
            )
        }

        audioRecord = initializedRecord
        uplinkQueue.clear()
        synchronized(reorderLock) {
            reorderSlots.clear()
            hasExpectedSeq = false
            expectedSeq = 0
            lastRxArrivalNs = 0L
            smoothedJitterMs = 6.0
            adaptiveOpus.reset()
            applyAdaptiveProfileLocked()
        }
        smoothedUplinkFill = 2.0
        driftRate = 1.0
        driftPhase = 0.0
        driftPrevSample = 0
        dcPrevIn = 0f
        dcPrevOut = 0f
        lastUplinkSample = 0
        uplinkHadUnderrun = false
        consecutiveWriteErrors = 0
        txFrameCount.set(0)
        rxFrameCount.set(0)
        nonZeroTxFrames.set(0)
        nonZeroRxFrames.set(0)
        writtenUplinkFrames.set(0)
        writeErrorCount.set(0)
        consecutiveZeroFrames.set(0)
        silentWarningLogged.set(false)
        writeErrorLogged.set(false)
        routeVerified.set(false)
        consecutiveLeakChecks.set(0)
        droppedNoTrackLogged.set(false)
        running.set(true)
        runCatching { initializedRecord.startRecording() }
        if (initializedRecord.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
            onDiagnostic("WARN: AudioRecord did not enter RECORDSTATE_RECORDING (state=${initializedRecord.recordingState}).")
        }

        captureJob = scope.launch(Dispatchers.IO) {
            runCatching { Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO) }
            val frame = ByteArray(TrrnConstants.PCM_BYTES_PER_FRAME)
            var readErrLogged = false
            while (isActive && running.get()) {
                val read = initializedRecord.read(frame, 0, frame.size)
                if (read == frame.size) {
                    removeDcOffsetInPlace(frame)
                    VoiceBoostProcessor.applyInPlace(frame, voiceBoostPercent)
                    val n = txFrameCount.incrementAndGet()
                    if (n == 1L) {
                        onDiagnostic("Capturing cellular call/ringback audio — streaming to Actor phone.")
                    }
                    if (hasAudiblePcm(frame, threshold = 8)) {
                        nonZeroTxFrames.incrementAndGet()
                        consecutiveZeroFrames.set(0)
                        silentWarningLogged.set(false)
                    } else {
                        val zeros = consecutiveZeroFrames.incrementAndGet()
                        if (zeros == 25L && silentWarningLogged.compareAndSet(false, true)) {
                            onDiagnostic("WARN: AudioRecord returned 25 consecutive silent frames — will retry capture source.")
                        }
                    }
                    onDownlinkTap?.invoke(frame)
                    onCapturedPcmFrame(frame.copyOf())
                } else if (read < 0) {
                    if (!readErrLogged) {
                        readErrLogged = true
                        onDiagnostic("WARN: AudioRecord.read returned error=$read (state=${initializedRecord.recordingState}).")
                    }
                    kotlinx.coroutines.delay(15L)
                }
            }
        }

        // Dedicated low-latency uplink writer with continuous 20ms keepalive silence so AudioFlinger
        // (MT6789 AudioALSAPlaybackHandlerVoice) never evicts incall_music_uplink via BUFFER TIMEOUT.
        val activeTrack = audioTrack
        val expectedSink = report.telephonyOutputDevice
        if (activeTrack != null) {
            playbackJob = scope.launch(Dispatchers.IO) {
                runCatching { Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO) }
                val silenceFrame = ByteArray(TrrnConstants.PCM_BYTES_PER_FRAME)
                val primeBatch = ArrayDeque<ByteArray>()
                var primed = false
                var primeWaits = 0
                var emptyPolls = 0
                while (isActive && running.get()) {
                    if (!primed) {
                        val next = uplinkQueue.poll(14L, TimeUnit.MILLISECONDS)
                        if (next != null) {
                            primeBatch.addLast(next)
                            val targetPrime = adaptivePrebufferFrames.coerceIn(2, 3)
                            while (primeBatch.size < targetPrime) {
                                val more = uplinkQueue.poll() ?: break
                                primeBatch.addLast(more)
                            }
                            if (primeBatch.size >= targetPrime || primeWaits >= 1) {
                                primed = true
                                primeWaits = 0
                                emptyPolls = 0
                                uplinkHadUnderrun = true
                                val head = primeBatch.removeFirst()
                                if (!writeUplinkChunk(activeTrack, head, expectedSink)) break
                                continue
                            }
                            primeWaits++
                        } else if (primeBatch.isNotEmpty()) {
                            primed = true
                            primeWaits = 0
                            emptyPolls = 0
                            uplinkHadUnderrun = true
                            val head = primeBatch.removeFirst()
                            if (!writeUplinkChunk(activeTrack, head, expectedSink)) break
                            continue
                        }
                        // Continuous silence keepalive prevents AudioFlinger BUFFER TIMEOUT during dialing/priming
                        if (!writeUplinkChunk(activeTrack, silenceFrame, expectedSink, isKeepalive = true)) break
                        continue
                    }
                    val next = if (primeBatch.isNotEmpty()) primeBatch.removeFirst() else uplinkQueue.poll(20L, TimeUnit.MILLISECONDS)
                    if (next != null) {
                        emptyPolls = 0
                        if (!writeUplinkChunk(activeTrack, next, expectedSink)) break
                    } else {
                        emptyPolls++
                        if (emptyPolls == 1) {
                            val plcFrame = onConcealFrame?.invoke()
                            if (plcFrame != null && plcFrame.isNotEmpty()) {
                                if (!writeUplinkChunk(activeTrack, plcFrame, expectedSink)) break
                            } else if (lastUplinkSample != 0) {
                                val tailFrame = buildSmoothTailFrame(lastUplinkSample)
                                lastUplinkSample = 0
                                uplinkHadUnderrun = true
                                if (!writeUplinkChunk(activeTrack, tailFrame, expectedSink)) break
                            } else {
                                if (!writeUplinkChunk(activeTrack, silenceFrame, expectedSink, isKeepalive = true)) break
                            }
                        } else if (emptyPolls == 2) {
                            bumpAdaptiveJitter(6.0)
                            val plcFrame = onConcealFrame?.invoke()
                            if (plcFrame != null && plcFrame.isNotEmpty()) {
                                if (!writeUplinkChunk(activeTrack, plcFrame, expectedSink)) break
                            } else if (lastUplinkSample != 0) {
                                val tailFrame = buildSmoothTailFrame(lastUplinkSample)
                                lastUplinkSample = 0
                                uplinkHadUnderrun = true
                                if (!writeUplinkChunk(activeTrack, tailFrame, expectedSink)) break
                            } else {
                                if (!writeUplinkChunk(activeTrack, silenceFrame, expectedSink, isKeepalive = true)) break
                            }
                        } else {
                            // Keep feeding silence frames so AudioFlinger never drops the uplink track
                            if (!writeUplinkChunk(activeTrack, silenceFrame, expectedSink, isKeepalive = true)) break
                        }
                        if (emptyPolls >= 8) {
                            primed = false
                            emptyPolls = 0
                            uplinkHadUnderrun = true
                        }
                    }
                }
            }
        }

        return report
    }

    private fun writeUplinkChunk(
        activeTrack: AudioTrack,
        next: ByteArray,
        expectedSink: AudioDeviceInfo?,
        isKeepalive: Boolean = false
    ): Boolean {
        if (!running.get() || audioTrack !== activeTrack) return false
        val baseFrame = if (!isKeepalive && uplinkHadUnderrun && next.size >= 64) {
            uplinkHadUnderrun = false
            driftPhase = 0.0
            crossfadeEdgeIn(next, lastUplinkSample, samples = 32)
        } else {
            next
        }
        val outFrame = if (!isKeepalive && baseFrame.size == TrrnConstants.PCM_BYTES_PER_FRAME) {
            applyClockDriftResample(baseFrame)
        } else {
            baseFrame
        }
        if (!isKeepalive && outFrame.size >= 2) {
            val idx = outFrame.size - 2
            lastUplinkSample = ((outFrame[idx + 1].toInt() shl 8) or (outFrame[idx].toInt() and 0xFF)).toShort().toInt()
        }
        val written = runCatching {
            activeTrack.write(outFrame, 0, outFrame.size, AudioTrack.WRITE_BLOCKING)
        }.getOrElse { err ->
            if (writeErrorLogged.compareAndSet(false, true)) {
                onDiagnostic("ERROR: Uplink AudioTrack.write threw: ${err.message}")
            }
            -1
        }
        if (written < 0) {
            writeErrorCount.incrementAndGet()
            consecutiveWriteErrors++
            if (writeErrorLogged.compareAndSet(false, true)) {
                onDiagnostic("ERROR: Uplink AudioTrack.write returned $written (state=${activeTrack.playState}).")
            }
            if (consecutiveWriteErrors >= 25) {
                onDiagnostic("ERROR: Stopping uplink writer after $consecutiveWriteErrors consecutive AudioTrack.write errors.")
                return false
            }
            runCatching { Thread.sleep(15L) }
            return true
        }
        consecutiveWriteErrors = 0
        if (written > 0 && !isKeepalive) {
            val total = writtenUplinkFrames.incrementAndGet()
            val shouldCheckRoute = total == 1L || total == 10L || total == 25L || total == 60L || (total > 60L && total % 60L == 0L)
            if (shouldCheckRoute) {
                val actualType = runCatching { activeTrack.routedDevice?.type }.getOrNull()
                if (actualType == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER || actualType == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE) {
                    expectedSink?.let { runCatching { activeTrack.setPreferredDevice(it) } }
                    val afterRetry = runCatching { activeTrack.routedDevice?.type }.getOrNull()
                    if (afterRetry == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER || afterRetry == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE) {
                        if (consecutiveLeakChecks.incrementAndGet() >= 3L) {
                            onDiagnostic("WARN: Uplink AudioTrack leaked to physical device type=$afterRetry — halting track to block Android speaker leak.")
                            releaseUplinkTrack()
                            return false
                        }
                    } else {
                        consecutiveLeakChecks.set(0)
                    }
                } else {
                    if (actualType != null && actualType != AudioDeviceInfo.TYPE_TELEPHONY) {
                        expectedSink?.let { runCatching { activeTrack.setPreferredDevice(it) } }
                    }
                    consecutiveLeakChecks.set(0)
                    if (total == 10L && routeVerified.compareAndSet(false, true)) {
                        onDiagnostic("Uplink verified: routedDevice=${actualType ?: "TYPE_TELEPHONY"}, nonZeroRx=${nonZeroRxFrames.get()}/${rxFrameCount.get()}.")
                    }
                }
            } else if (total == 100L) {
                onDiagnostic("Uplink health: rx=${rxFrameCount.get()}, nonZeroRx=${nonZeroRxFrames.get()}, written=$total, errs=${writeErrorCount.get()}.")
            }
        }
        return true
    }

    fun refreshUplinkVolume() {
        if (running.get() && audioTrack != null) {
            boostTelephonyTxDeviceVolume()
        }
    }

    fun isCapturing(): Boolean = running.get() && captureJob?.isActive == true

    fun isCapturingNonZero(): Boolean = isCapturing() && nonZeroTxFrames.get() > 0L

    fun hasSilentCaptureWarning(): Boolean = isCapturing() && consecutiveZeroFrames.get() >= 25L

    fun hasTelephonySink(): Boolean =
        audioManager?.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            ?.any { it.type == AudioDeviceInfo.TYPE_TELEPHONY } == true

    fun isUplinkTrackActive(): Boolean = running.get() && audioTrack != null

    fun isUplinkUsingVoiceStream(): Boolean = running.get() && audioTrack != null && uplinkUsesVoiceStream

    fun writeRemoteUplinkPcm(pcmFrame: ByteArray) {
        enqueueUplinkOrdered(pcmFrame)
    }

    fun writeRemoteUplinkPcm(seq: Int, pcmFrame: ByteArray) {
        enqueueReorderEntry(seq, ReorderEntry(flags = 0, payload = pcmFrame, isPreDecoded = true))
    }

    fun writeRemoteUplinkRawFrame(seq: Int, flags: Int, payload: ByteArray) {
        enqueueReorderEntry(seq, ReorderEntry(flags = flags, payload = payload, isPreDecoded = false))
    }

    private fun decodeEntry(entry: ReorderEntry): ByteArray? {
        return if (entry.isPreDecoded) {
            entry.payload.takeIf { it.isNotEmpty() }
        } else {
            onDecodeRawFrame?.invoke(entry.flags, entry.payload)?.takeIf { it.isNotEmpty() }
        }
    }

    private fun enqueueReorderEntry(seq: Int, entry: ReorderEntry) {
        if (!running.get()) return
        if (audioTrack == null) {
            if (droppedNoTrackLogged.compareAndSet(false, true)) {
                onDiagnostic("WARN: Dropping iPhone mic packets because Android TYPE_TELEPHONY uplink AudioTrack is inactive.")
            }
            return
        }
        val ops = mutableListOf<PendingDecodeOp>()
        var adaptiveHint: AdaptiveOpusTarget? = null
        var windowRx = 0
        var windowLost = 0
        val nowNs = System.nanoTime()
        val nowMs = nowNs / 1_000_000L
        synchronized(reorderLock) {
            updateAdaptiveJitterLocked(nowNs)
            if (!hasExpectedSeq) {
                hasExpectedSeq = true
                expectedSeq = seq + 1
                windowRx++
                ops.add(PendingDecodeOp.Decode(entry))
            } else {
                val delta = seq - expectedSeq
                when {
                    delta == 0 -> {
                        windowRx++
                        ops.add(PendingDecodeOp.Decode(entry))
                        expectedSeq++
                        while (true) {
                            val next = reorderSlots.remove(expectedSeq) ?: break
                            windowRx++
                            ops.add(PendingDecodeOp.Decode(next))
                            expectedSeq++
                        }
                    }
                    delta < 0 && delta > -40 -> {
                        return
                    }
                    delta <= -40 || delta > 40 -> {
                        reorderSlots.clear()
                        adaptiveOpus.reset()
                        expectedSeq = seq + 1
                        windowRx++
                        ops.add(PendingDecodeOp.Decode(entry))
                    }
                    else -> {
                        if (!reorderSlots.containsKey(seq)) {
                            reorderSlots[seq] = entry
                        }
                        while (reorderSlots.size > adaptiveReorderCap) {
                            val minKey = reorderSlots.keys.minOrNull() ?: break
                            val minEntry = reorderSlots.remove(minKey) ?: break
                            val gap = minKey - expectedSeq
                            if (gap in 1..4) {
                                windowLost += gap
                                smoothedJitterMs = (smoothedJitterMs + 4.0).coerceAtMost(60.0)
                                applyAdaptiveProfileLocked()
                                if (gap > 1) {
                                    repeat(gap - 1) {
                                        ops.add(PendingDecodeOp.Conceal)
                                    }
                                }
                                ops.add(
                                    PendingDecodeOp.FecOrConceal(
                                        flags = minEntry.flags,
                                        payload = minEntry.payload,
                                        isPreDecoded = minEntry.isPreDecoded
                                    )
                                )
                            } else if (gap > 4) {
                                windowLost += gap.coerceAtMost(12)
                            }
                            expectedSeq = minKey + 1
                            windowRx++
                            ops.add(PendingDecodeOp.Decode(minEntry))
                            while (true) {
                                val next = reorderSlots.remove(expectedSeq) ?: break
                                windowRx++
                                ops.add(PendingDecodeOp.Decode(next))
                                expectedSeq++
                            }
                        }
                    }
                }
            }
            adaptiveHint = adaptiveOpus.recordWindow(windowRx, windowLost, smoothedJitterMs, nowMs)
        }
        adaptiveHint?.let { target ->
            onAdaptiveCodecHint?.invoke(target.bitrateBps, target.packetLossPercent, target.complexity)
        }
        for (op in ops) {
            when (op) {
                is PendingDecodeOp.Decode -> decodeEntry(op.entry)?.let { enqueueUplinkOrdered(it) }
                is PendingDecodeOp.FecOrConceal -> {
                    val recovered = if (!op.isPreDecoded && (op.flags and 0x04) != 0) {
                        onDecodeFecFrame?.invoke(op.flags, op.payload)?.takeIf { it.isNotEmpty() }
                    } else {
                        null
                    }
                    val filler = recovered ?: onConcealFrame?.invoke()
                    if (filler != null && filler.isNotEmpty()) {
                        enqueueUplinkOrdered(filler)
                    }
                }
                PendingDecodeOp.Conceal -> {
                    onConcealFrame?.invoke()?.takeIf { it.isNotEmpty() }?.let { enqueueUplinkOrdered(it) }
                }
            }
        }
    }

    private sealed class PendingDecodeOp {
        data class Decode(val entry: ReorderEntry) : PendingDecodeOp()
        data class FecOrConceal(val flags: Int, val payload: ByteArray, val isPreDecoded: Boolean) : PendingDecodeOp()
        data object Conceal : PendingDecodeOp()
    }

    private fun enqueueUplinkOrdered(pcmFrame: ByteArray) {
        if (!running.get() || audioTrack == null) return
        val n = rxFrameCount.incrementAndGet()
        if (hasAudiblePcm(pcmFrame, threshold = 12)) {
            val nz = nonZeroRxFrames.incrementAndGet()
            if (nz == 1L) {
                onDiagnostic("Receiving live voice audio from iPhone mic (first non-zero frame #$n).")
            }
        }
        if (n == 1L) {
            onDiagnostic("Receiving Actor mic UDP packets (frame=${pcmFrame.size}B).")
        } else if (n == 100L && nonZeroRxFrames.get() == 0L) {
            onDiagnostic("WARN: Received 100 iPhone mic frames but all were silent — check iPhone Microphone permission / mute.")
        }
        // iOS mic resampler already applies balanced AGC + soft limiting; cap extra uplink boost
        // at 125% so loud double-talk never slams the carrier modem's echo canceller into clipping.
        val uplinkBoostPercent = voiceBoostPercent.coerceAtMost(125)
        val boostedFrame = VoiceBoostProcessor.applyCopy(pcmFrame, uplinkBoostPercent)
        onUplinkTap?.invoke(boostedFrame)
        // Adaptively cap queue depth so call delay stays tight and never drifts upward
        val maxCap = adaptiveMaxQueueFrames.coerceIn(6, 10)
        if (uplinkQueue.size >= maxCap || !uplinkQueue.offer(boostedFrame)) {
            val targetKeep = adaptivePrebufferFrames.coerceIn(2, maxCap - 1)
            while (uplinkQueue.size > targetKeep) {
                uplinkQueue.poll()
            }
            uplinkHadUnderrun = true
            uplinkQueue.offer(boostedFrame)
        }
    }

    private fun updateAdaptiveJitterLocked(nowNs: Long) {
        if (lastRxArrivalNs > 0L) {
            val deltaMs = (nowNs - lastRxArrivalNs) / 1_000_000.0
            if (deltaMs > 0.0 && deltaMs < 250.0) {
                val instJitter = kotlin.math.abs(deltaMs - 20.0)
                val alpha = if (instJitter > smoothedJitterMs) 0.20 else 0.08
                smoothedJitterMs += alpha * (instJitter - smoothedJitterMs)
                smoothedJitterMs = smoothedJitterMs.coerceAtMost(60.0)
                applyAdaptiveProfileLocked()
            }
        }
        lastRxArrivalNs = nowNs
    }

    private fun bumpAdaptiveJitter(deltaMs: Double) {
        synchronized(reorderLock) {
            smoothedJitterMs = (smoothedJitterMs + deltaMs).coerceAtMost(60.0)
            applyAdaptiveProfileLocked()
        }
    }

    private fun applyAdaptiveProfileLocked() {
        when {
            smoothedJitterMs < 6.0 -> {
                adaptivePrebufferFrames = 2  // 40ms ultra-low delay on dedicated Hotspot call link
                adaptiveMaxQueueFrames = 6   // 120ms
                adaptiveReorderCap = 2       // 40ms
            }
            smoothedJitterMs < 18.0 -> {
                adaptivePrebufferFrames = 2  // 40ms normal 2.4 GHz link
                adaptiveMaxQueueFrames = 7   // 140ms
                adaptiveReorderCap = 3       // 60ms
            }
            smoothedJitterMs < 35.0 -> {
                adaptivePrebufferFrames = 3  // 60ms noisy Wi-Fi
                adaptiveMaxQueueFrames = 8   // 160ms
                adaptiveReorderCap = 3       // 60ms
            }
            else -> {
                adaptivePrebufferFrames = 3  // 60ms weak link ceiling
                adaptiveMaxQueueFrames = 10  // 200ms
                adaptiveReorderCap = 4       // 80ms
            }
        }
    }

    private fun removeDcOffsetInPlace(frame: ByteArray) {
        val dcCoeff = 0.995f
        var i = 0
        while (i + 1 < frame.size) {
            val x = ((frame[i + 1].toInt() shl 8) or (frame[i].toInt() and 0xFF)).toShort().toFloat()
            val y = x - dcPrevIn + dcCoeff * dcPrevOut
            dcPrevIn = x
            dcPrevOut = y
            val clamped = y.toInt().coerceIn(-32767, 32767)
            frame[i] = (clamped and 0xFF).toByte()
            frame[i + 1] = ((clamped ushr 8) and 0xFF).toByte()
            i += 2
        }
    }

    private fun crossfadeEdgeIn(frame: ByteArray, prevSample: Int, samples: Int): ByteArray {
        val copy = frame.copyOf()
        val count = samples.coerceAtMost(copy.size / 2).coerceAtLeast(1)
        for (k in 0 until count) {
            val i = k * 2
            val s = ((copy[i + 1].toInt() shl 8) or (copy[i].toInt() and 0xFF)).toShort().toInt()
            val t = (k + 1).toFloat() / count.toFloat()
            val blended = ((1f - t) * prevSample + t * s).toInt().coerceIn(-32767, 32767)
            copy[i] = (blended and 0xFF).toByte()
            copy[i + 1] = ((blended ushr 8) and 0xFF).toByte()
        }
        return copy
    }

    private fun buildSmoothTailFrame(startSample: Int): ByteArray {
        val out = ByteArray(TrrnConstants.PCM_BYTES_PER_FRAME)
        var s = startSample.toFloat()
        var i = 0
        while (i + 1 < out.size) {
            s *= 0.96f
            val v = s.toInt().coerceIn(-32767, 32767)
            out[i] = (v and 0xFF).toByte()
            out[i + 1] = ((v ushr 8) and 0xFF).toByte()
            i += 2
        }
        return out
    }

    private fun applyClockDriftResample(frame: ByteArray): ByteArray {
        val fill = uplinkQueue.size.toDouble()
        smoothedUplinkFill += 0.06 * (fill - smoothedUplinkFill)
        val targetFill = adaptivePrebufferFrames.toDouble()
        val err = smoothedUplinkFill - targetFill
        val deadband = 0.75
        val desiredRate = if (kotlin.math.abs(err) <= deadband) {
            1.0
        } else {
            (1.0 + err / 1200.0).coerceIn(0.996, 1.004)
        }
        driftRate += 0.06 * (desiredRate - driftRate)

        val srcSamples = frame.size / 2
        val lastIdx = (srcSamples - 1) * 2
        val tailSample = ((frame[lastIdx + 1].toInt() shl 8) or (frame[lastIdx].toInt() and 0xFF)).toShort().toInt()
        if (kotlin.math.abs(driftRate - 1.0) < 0.00005 && driftPhase < 0.001) {
            driftPrevSample = tailSample
            return frame
        }

        // Smooth fractional linear interpolation (outputs 319..321 samples per 20ms frame)
        val out = ByteArray((srcSamples + 2) * 2)
        var pos = driftPhase
        var outCount = 0
        while (pos < srcSamples.toDouble() && outCount < srcSamples + 2) {
            val idx = pos.toInt()
            val frac = pos - idx.toDouble()
            val s0 = if (idx <= 0) {
                driftPrevSample
            } else {
                val p = (idx - 1) * 2
                ((frame[p + 1].toInt() shl 8) or (frame[p].toInt() and 0xFF)).toShort().toInt()
            }
            val s1 = if (idx < srcSamples) {
                val p = idx * 2
                ((frame[p + 1].toInt() shl 8) or (frame[p].toInt() and 0xFF)).toShort().toInt()
            } else {
                tailSample
            }
            val sample = (s0 + (s1 - s0) * frac).toInt().coerceIn(-32767, 32767)
            out[outCount * 2] = (sample and 0xFF).toByte()
            out[outCount * 2 + 1] = ((sample ushr 8) and 0xFF).toByte()
            outCount++
            pos += driftRate
        }
        driftPhase = (pos - srcSamples.toDouble()).coerceIn(0.0, 1.0)
        driftPrevSample = tailSample
        return if (outCount == out.size / 2) out else out.copyOf(outCount * 2)
    }

    @Volatile var onDownlinkTap: ((ByteArray) -> Unit)? = null
    @Volatile var onUplinkTap: ((ByteArray) -> Unit)? = null
    @Volatile var onConcealFrame: (() -> ByteArray?)? = null
    @Volatile var onDecodeRawFrame: ((Int, ByteArray) -> ByteArray?)? = null
    @Volatile var onDecodeFecFrame: ((Int, ByteArray) -> ByteArray?)? = null
    @Volatile var onAdaptiveCodecHint: ((Int, Int, Int) -> Unit)? = null

    private fun hasAudiblePcm(frame: ByteArray, threshold: Int): Boolean {
        var i = 0
        while (i + 1 < frame.size) {
            val sample = ((frame[i + 1].toInt() shl 8) or (frame[i].toInt() and 0xFF)).toShort().toInt()
            if (sample > threshold || sample < -threshold) {
                return true
            }
            i += 2
        }
        return false
    }

    @SuppressLint("PrivateApi")
    private fun boostTelephonyTxDeviceVolume() {
        val am = audioManager ?: return
        var inProcessOk = false
        runCatching {
            val maxMusic = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
            val maxVoice = am.getStreamMaxVolume(AudioManager.STREAM_VOICE_CALL).coerceAtLeast(1)
            val audioSystemClass = Class.forName("android.media.AudioSystem")
            val method = audioSystemClass.getMethod(
                "setStreamVolumeIndex",
                Int::class.javaPrimitiveType,
                Int::class.javaPrimitiveType,
                Int::class.javaPrimitiveType
            )
            val r1 = runCatching { method.invoke(null, AudioManager.STREAM_MUSIC, maxMusic, DEVICE_OUT_TELEPHONY_TX) as? Int ?: 0 }.getOrDefault(-1)
            val r2 = runCatching { method.invoke(null, AudioManager.STREAM_VOICE_CALL, maxVoice, DEVICE_OUT_TELEPHONY_TX) as? Int ?: 0 }.getOrDefault(-1)
            inProcessOk = (r1 == 0 && r2 == 0)
        }
        if (!inProcessOk) {
            // App UID may be rejected by AudioPolicyService — boost DEVICE_OUT_TELEPHONY_TX as UID 0 root
            runCatching {
                val ok = TrrnRootBridgeClient.boostTelephonyTxVolume(context)
                if (ok) {
                    onDiagnostic("Boosted telephony TX uplink volume via root (UID 0).")
                } else {
                    onDiagnostic("WARN: Root boostTxVolume did not succeed — check Magisk/root access.")
                }
            }
        }
    }

    private fun releaseUplinkTrack() {
        val track = audioTrack
        audioTrack = null
        uplinkUsesVoiceStream = false
        runCatching {
            track?.stop()
            track?.release()
        }
        if (incallMusicEnabledSet) {
            incallMusicEnabledSet = false
            runCatching { audioManager?.setParameters("incall_music_enabled=false") }
        }
    }

    fun stopBridge() {
        running.set(false)
        txFrameCount.set(0)
        rxFrameCount.set(0)
        nonZeroTxFrames.set(0)
        nonZeroRxFrames.set(0)
        writtenUplinkFrames.set(0)
        writeErrorCount.set(0)
        consecutiveZeroFrames.set(0)
        silentWarningLogged.set(false)
        writeErrorLogged.set(false)
        routeVerified.set(false)
        consecutiveLeakChecks.set(0)
        droppedNoTrackLogged.set(false)
        uplinkQueue.clear()
        synchronized(reorderLock) {
            reorderSlots.clear()
            hasExpectedSeq = false
            expectedSeq = 0
            lastRxArrivalNs = 0L
            smoothedJitterMs = 6.0
            adaptiveOpus.reset()
            applyAdaptiveProfileLocked()
        }
        smoothedUplinkFill = 2.0
        driftRate = 1.0
        driftPhase = 0.0
        driftPrevSample = 0
        dcPrevIn = 0f
        dcPrevOut = 0f
        lastUplinkSample = 0
        uplinkHadUnderrun = false
        captureJob?.cancel()
        captureJob = null
        playbackJob?.cancel()
        playbackJob = null
        runCatching {
            audioRecord?.stop()
            audioRecord?.release()
        }
        audioRecord = null
        releaseUplinkTrack()
    }

    companion object {
        private const val DEVICE_OUT_TELEPHONY_TX = 0x10000
    }
}
