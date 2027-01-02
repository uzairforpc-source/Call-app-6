package com.trrn.relay.protocol

/**
 * Optional JNI binding to native C libopus (libtrrn_opus.so).
 * Silently reports isLoaded = false on JVM unit tests or unsupported ABIs so OpusCodec
 * falls back seamlessly to pure-Java Concentus.
 */
object NativeOpus {
    val isLoaded: Boolean = runCatching {
        System.loadLibrary("trrn_opus")
        true
    }.getOrDefault(false)

    @JvmStatic
    external fun nativeCreateEncoder(
        sampleRate: Int,
        channels: Int,
        bitrateBps: Int,
        complexity: Int,
        packetLossPerc: Int
    ): Long

    @JvmStatic
    external fun nativeDestroyEncoder(handle: Long)

    @JvmStatic
    external fun nativeConfigureEncoder(
        handle: Long,
        bitrateBps: Int,
        complexity: Int,
        packetLossPerc: Int,
        enableFec: Int
    ): Int

    @JvmStatic
    external fun nativeResetEncoder(
        handle: Long,
        bitrateBps: Int,
        complexity: Int,
        packetLossPerc: Int
    ): Int

    @JvmStatic
    external fun nativeEncode(
        handle: Long,
        pcmLe: ByteArray,
        frameSamples: Int,
        channels: Int,
        outBuf: ByteArray
    ): Int

    @JvmStatic
    external fun nativeCreateDecoder(sampleRate: Int, channels: Int): Long

    @JvmStatic
    external fun nativeDestroyDecoder(handle: Long)

    @JvmStatic
    external fun nativeResetDecoder(handle: Long): Int

    @JvmStatic
    external fun nativeDecode(
        handle: Long,
        opusPacket: ByteArray?,
        maxFrameSamples: Int,
        channels: Int,
        decodeFec: Int,
        outPcm: ByteArray
    ): Int
}
