/*
 * trrn_opus_jni.c — Zero-GC JNI bridge to native C libopus for Android Gateway.
 * Uses integer handle casts via intptr_t for warning-free arm64-v8a and armeabi-v7a builds,
 * and byte-level little-endian PCM packing to avoid any unaligned access on 32-bit ARM.
 */

#include <jni.h>
#include <opus.h>
#include <stdint.h>
#include <stdlib.h>

#define TRRN_MAX_DECODE_SAMPLES 960
#define TRRN_MAX_PACKET_BYTES 1275

static int apply_encoder_settings(
    OpusEncoder *enc,
    int32_t bitrate_bps,
    int32_t complexity,
    int32_t packet_loss_perc,
    int32_t enable_fec
) {
    if (!enc) return OPUS_BAD_ARG;

    int32_t br = bitrate_bps;
    if (br < 6000) br = 6000;
    if (br > 48000) br = 48000;

    int32_t cx = complexity;
    if (cx < 0) cx = 0;
    if (cx > 10) cx = 10;

    int32_t loss = packet_loss_perc;
    if (loss < 0) loss = 0;
    if (loss > 100) loss = 100;

    int32_t fec = enable_fec ? 1 : 0;
    int rc;

    rc = opus_encoder_ctl(enc, OPUS_SET_BITRATE((opus_int32)br));
    if (rc != OPUS_OK) return rc;
    rc = opus_encoder_ctl(enc, OPUS_SET_COMPLEXITY((opus_int32)cx));
    if (rc != OPUS_OK) return rc;
    rc = opus_encoder_ctl(enc, OPUS_SET_SIGNAL((opus_int32)OPUS_SIGNAL_VOICE));
    if (rc != OPUS_OK) return rc;
    rc = opus_encoder_ctl(enc, OPUS_SET_INBAND_FEC((opus_int32)fec));
    if (rc != OPUS_OK) return rc;
    rc = opus_encoder_ctl(enc, OPUS_SET_PACKET_LOSS_PERC((opus_int32)loss));
    if (rc != OPUS_OK) return rc;
    /* Keep DTX disabled so pauses between words never trigger sudden comfort-noise steps. */
    rc = opus_encoder_ctl(enc, OPUS_SET_DTX((opus_int32)0));
    if (rc != OPUS_OK) return rc;
    return OPUS_OK;
}

JNIEXPORT jlong JNICALL
Java_com_trrn_relay_protocol_NativeOpus_nativeCreateEncoder(
    JNIEnv *env,
    jclass clazz,
    jint sample_rate,
    jint channels,
    jint bitrate_bps,
    jint complexity,
    jint packet_loss_perc
) {
    (void)env;
    (void)clazz;
    int err = OPUS_OK;
    OpusEncoder *enc = opus_encoder_create((opus_int32)sample_rate, (int)channels, OPUS_APPLICATION_VOIP, &err);
    if (err != OPUS_OK || !enc) {
        if (enc) opus_encoder_destroy(enc);
        return 0;
    }
    if (apply_encoder_settings(enc, (int32_t)bitrate_bps, (int32_t)complexity, (int32_t)packet_loss_perc, 1) != OPUS_OK) {
        opus_encoder_destroy(enc);
        return 0;
    }
    return (jlong)(intptr_t)enc;
}

JNIEXPORT void JNICALL
Java_com_trrn_relay_protocol_NativeOpus_nativeDestroyEncoder(
    JNIEnv *env,
    jclass clazz,
    jlong handle
) {
    (void)env;
    (void)clazz;
    OpusEncoder *enc = (OpusEncoder *)(intptr_t)handle;
    if (enc) {
        opus_encoder_destroy(enc);
    }
}

JNIEXPORT jint JNICALL
Java_com_trrn_relay_protocol_NativeOpus_nativeConfigureEncoder(
    JNIEnv *env,
    jclass clazz,
    jlong handle,
    jint bitrate_bps,
    jint complexity,
    jint packet_loss_perc,
    jint enable_fec
) {
    (void)env;
    (void)clazz;
    OpusEncoder *enc = (OpusEncoder *)(intptr_t)handle;
    if (!enc) return (jint)OPUS_BAD_ARG;
    return (jint)apply_encoder_settings(enc, (int32_t)bitrate_bps, (int32_t)complexity, (int32_t)packet_loss_perc, (int32_t)enable_fec);
}

JNIEXPORT jint JNICALL
Java_com_trrn_relay_protocol_NativeOpus_nativeResetEncoder(
    JNIEnv *env,
    jclass clazz,
    jlong handle,
    jint bitrate_bps,
    jint complexity,
    jint packet_loss_perc
) {
    (void)env;
    (void)clazz;
    OpusEncoder *enc = (OpusEncoder *)(intptr_t)handle;
    if (!enc) return (jint)OPUS_BAD_ARG;
    int rc = opus_encoder_ctl(enc, OPUS_RESET_STATE);
    if (rc != OPUS_OK) return (jint)rc;
    return (jint)apply_encoder_settings(enc, (int32_t)bitrate_bps, (int32_t)complexity, (int32_t)packet_loss_perc, 1);
}

JNIEXPORT jint JNICALL
Java_com_trrn_relay_protocol_NativeOpus_nativeEncode(
    JNIEnv *env,
    jclass clazz,
    jlong handle,
    jbyteArray pcm_le,
    jint frame_samples,
    jint channels,
    jbyteArray out_buf
) {
    (void)clazz;
    OpusEncoder *enc = (OpusEncoder *)(intptr_t)handle;
    if (!enc || !pcm_le || !out_buf || frame_samples <= 0 || channels <= 0) {
        return -1;
    }

    int total_samples = (int)frame_samples * (int)channels;
    if (total_samples > TRRN_MAX_DECODE_SAMPLES) {
        return -1;
    }
    jsize in_len = (*env)->GetArrayLength(env, pcm_le);
    if (in_len < total_samples * 2) {
        return -1;
    }
    jsize out_cap = (*env)->GetArrayLength(env, out_buf);
    if (out_cap <= 0) {
        return -1;
    }
    if (out_cap > TRRN_MAX_PACKET_BYTES) {
        out_cap = TRRN_MAX_PACKET_BYTES;
    }

    jbyte raw_pcm[TRRN_MAX_DECODE_SAMPLES * 2];
    (*env)->GetByteArrayRegion(env, pcm_le, 0, total_samples * 2, raw_pcm);

    opus_int16 pcm[TRRN_MAX_DECODE_SAMPLES];
    int i;
    for (i = 0; i < total_samples; i++) {
        uint16_t lo = (uint16_t)(uint8_t)raw_pcm[i * 2];
        uint16_t hi = (uint16_t)(uint8_t)raw_pcm[i * 2 + 1];
        pcm[i] = (opus_int16)(int16_t)((hi << 8) | lo);
    }

    unsigned char encoded[TRRN_MAX_PACKET_BYTES];
    opus_int32 encoded_len = opus_encode(enc, pcm, (int)frame_samples, encoded, (opus_int32)out_cap);
    if (encoded_len <= 0) {
        return -1;
    }
    (*env)->SetByteArrayRegion(env, out_buf, 0, (jsize)encoded_len, (const jbyte *)encoded);
    return (jint)encoded_len;
}

JNIEXPORT jlong JNICALL
Java_com_trrn_relay_protocol_NativeOpus_nativeCreateDecoder(
    JNIEnv *env,
    jclass clazz,
    jint sample_rate,
    jint channels
) {
    (void)env;
    (void)clazz;
    int err = OPUS_OK;
    OpusDecoder *dec = opus_decoder_create((opus_int32)sample_rate, (int)channels, &err);
    if (err != OPUS_OK || !dec) {
        if (dec) opus_decoder_destroy(dec);
        return 0;
    }
    return (jlong)(intptr_t)dec;
}

JNIEXPORT void JNICALL
Java_com_trrn_relay_protocol_NativeOpus_nativeDestroyDecoder(
    JNIEnv *env,
    jclass clazz,
    jlong handle
) {
    (void)env;
    (void)clazz;
    OpusDecoder *dec = (OpusDecoder *)(intptr_t)handle;
    if (dec) {
        opus_decoder_destroy(dec);
    }
}

JNIEXPORT jint JNICALL
Java_com_trrn_relay_protocol_NativeOpus_nativeResetDecoder(
    JNIEnv *env,
    jclass clazz,
    jlong handle
) {
    (void)env;
    (void)clazz;
    OpusDecoder *dec = (OpusDecoder *)(intptr_t)handle;
    if (!dec) return (jint)OPUS_BAD_ARG;
    return (jint)opus_decoder_ctl(dec, OPUS_RESET_STATE);
}

JNIEXPORT jint JNICALL
Java_com_trrn_relay_protocol_NativeOpus_nativeDecode(
    JNIEnv *env,
    jclass clazz,
    jlong handle,
    jbyteArray opus_packet,
    jint max_frame_samples,
    jint channels,
    jint decode_fec,
    jbyteArray out_pcm
) {
    (void)clazz;
    OpusDecoder *dec = (OpusDecoder *)(intptr_t)handle;
    if (!dec || !out_pcm || max_frame_samples <= 0 || channels <= 0) {
        return -1;
    }
    if (max_frame_samples > TRRN_MAX_DECODE_SAMPLES) {
        max_frame_samples = TRRN_MAX_DECODE_SAMPLES;
    }
    if ((int)max_frame_samples * (int)channels > TRRN_MAX_DECODE_SAMPLES) {
        return -1;
    }

    unsigned char packet_buf[TRRN_MAX_PACKET_BYTES];
    const unsigned char *in_ptr = NULL;
    opus_int32 in_len = 0;

    if (opus_packet != NULL) {
        jsize pkt_len = (*env)->GetArrayLength(env, opus_packet);
        if (pkt_len <= 0 || pkt_len > TRRN_MAX_PACKET_BYTES) {
            return -1;
        }
        (*env)->GetByteArrayRegion(env, opus_packet, 0, pkt_len, (jbyte *)packet_buf);
        in_ptr = packet_buf;
        in_len = (opus_int32)pkt_len;
    }

    opus_int16 pcm[TRRN_MAX_DECODE_SAMPLES];
    int decoded_samples = opus_decode(
        dec,
        in_ptr,
        in_len,
        pcm,
        (int)max_frame_samples,
        decode_fec ? 1 : 0
    );
    if (decoded_samples <= 0) {
        return -1;
    }

    int total_samples = decoded_samples * (int)channels;
    int out_bytes = total_samples * 2;
    jsize out_cap = (*env)->GetArrayLength(env, out_pcm);
    if (out_cap < out_bytes) {
        return -1;
    }

    jbyte raw_out[TRRN_MAX_DECODE_SAMPLES * 2];
    int i;
    for (i = 0; i < total_samples; i++) {
        uint16_t bits = (uint16_t)pcm[i];
        raw_out[i * 2] = (jbyte)(bits & 0xFF);
        raw_out[i * 2 + 1] = (jbyte)((bits >> 8) & 0xFF);
    }
    (*env)->SetByteArrayRegion(env, out_pcm, 0, (jsize)out_bytes, raw_out);
    return (jint)out_bytes;
}
