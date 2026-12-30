package com.trrn.relay.protocol

import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.util.Base64
import java.util.concurrent.atomic.AtomicLong
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Application-layer WebSocket signaling encryption (SIG_ENC v1).
 *
 * Uses ephemeral ECDH P-256 (secp256r1) key agreement with uncompressed 65-byte ANSI X9.63
 * public keys (interoperable with Apple CryptoKit `x963Representation`), SHA-256 directional
 * key derivation (:g2t / :t2g), AES-256-GCM with per-frame random 96-bit nonces and
 * direction/sequence AAD, plus strictly monotonic sequence replay protection.
 */
class SignalingCipher private constructor(
    private val sendKey: SecretKeySpec,
    private val recvKey: SecretKeySpec,
    private val sendDir: String,
    private val recvDir: String
) {
    private val sendSeq = AtomicLong(0L)
    private val recvLock = Any()
    private var lastRecvSeq = -1L
    private val secureRandom = SecureRandom()

    fun encryptEnvelope(innerJson: String, envelopeType: String = "SIG_ENC"): SignalingEnvelope {
        val seq = sendSeq.getAndIncrement()
        val nonce = ByteArray(NONCE_BYTES).also { secureRandom.nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, sendKey, GCMParameterSpec(TAG_BITS, nonce))
        cipher.updateAAD(aadBytes(sendDir, seq))
        val ciphertext = cipher.doFinal(innerJson.toByteArray(Charsets.UTF_8))
        return SignalingEnvelope(
            type = envelopeType,
            sigSeq = seq,
            encNonce = Base64.getEncoder().encodeToString(nonce),
            encPayload = Base64.getEncoder().encodeToString(ciphertext)
        )
    }

    fun decryptEnvelope(wrapper: SignalingEnvelope): String? {
        val seq = wrapper.sigSeq ?: return null
        val nonceB64 = wrapper.encNonce ?: return null
        val payloadB64 = wrapper.encPayload ?: return null
        if (seq < 0L) return null

        val nonce = runCatching { Base64.getDecoder().decode(nonceB64) }.getOrNull() ?: return null
        val ciphertext = runCatching { Base64.getDecoder().decode(payloadB64) }.getOrNull() ?: return null
        if (nonce.size != NONCE_BYTES || ciphertext.size < TAG_BYTES) return null

        val plainBytes = runCatching {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, recvKey, GCMParameterSpec(TAG_BITS, nonce))
            cipher.updateAAD(aadBytes(recvDir, seq))
            cipher.doFinal(ciphertext)
        }.getOrNull() ?: return null

        // Enforce strictly monotonic sequence numbers only AFTER GCM authentication succeeds
        synchronized(recvLock) {
            if (seq <= lastRecvSeq) return null
            lastRecvSeq = seq
        }
        return String(plainBytes, Charsets.UTF_8)
    }

    /**
     * Generates a gateway-side ephemeral handshake offer sent inside HELLO.
     */
    class GatewayHandshake internal constructor(
        private val keyPair: KeyPair,
        val publicKeyB64: String,
        val saltB64: String,
        private val saltBytes: ByteArray
    ) {
        fun complete(clientPublicKeyB64: String): SignalingCipher? {
            val peerPub = runCatching { decodeX963PublicKey(clientPublicKeyB64) }.getOrNull() ?: return null
            val shared = runCatching { computeEcdhSecret(keyPair, peerPub) }.getOrNull() ?: return null
            val g2t = deriveDirectionalKey(shared, saltBytes, DIR_G2T)
            val t2g = deriveDirectionalKey(shared, saltBytes, DIR_T2G)
            return SignalingCipher(sendKey = g2t, recvKey = t2g, sendDir = DIR_G2T, recvDir = DIR_T2G)
        }
    }

    /**
     * Result of terminal-side handshake completion against a gateway HELLO offer.
     */
    class TerminalSession internal constructor(
        val clientPublicKeyB64: String,
        val cipher: SignalingCipher
    )

    companion object {
        const val DIR_G2T = "g2t"
        const val DIR_T2G = "t2g"
        private const val NONCE_BYTES = 12
        private const val TAG_BYTES = 16
        private const val TAG_BITS = 128
        private const val SALT_BYTES = 32
        private const val X963_KEY_BYTES = 65

        private val p256Spec: ECParameterSpec by lazy {
            val params = AlgorithmParameters.getInstance("EC")
            params.init(ECGenParameterSpec("secp256r1"))
            params.getParameterSpec(ECParameterSpec::class.java)
        }

        fun createGatewayHandshake(): GatewayHandshake {
            val kp = generateP256KeyPair()
            val pubBytes = encodeX963PublicKey(kp.public as ECPublicKey)
            val salt = ByteArray(SALT_BYTES).also { SecureRandom().nextBytes(it) }
            val b64 = Base64.getEncoder()
            return GatewayHandshake(
                keyPair = kp,
                publicKeyB64 = b64.encodeToString(pubBytes),
                saltB64 = b64.encodeToString(salt),
                saltBytes = salt
            )
        }

        fun acceptGatewayHandshake(gatewayPubB64: String, saltB64: String): TerminalSession? {
            val peerPub = runCatching { decodeX963PublicKey(gatewayPubB64) }.getOrNull() ?: return null
            val saltBytes = runCatching { Base64.getDecoder().decode(saltB64) }.getOrNull() ?: return null
            if (saltBytes.size < 16) return null
            val kp = runCatching { generateP256KeyPair() }.getOrNull() ?: return null
            val shared = runCatching { computeEcdhSecret(kp, peerPub) }.getOrNull() ?: return null
            val g2t = deriveDirectionalKey(shared, saltBytes, DIR_G2T)
            val t2g = deriveDirectionalKey(shared, saltBytes, DIR_T2G)
            val clientPubB64 = Base64.getEncoder().encodeToString(encodeX963PublicKey(kp.public as ECPublicKey))
            return TerminalSession(
                clientPublicKeyB64 = clientPubB64,
                cipher = SignalingCipher(sendKey = t2g, recvKey = g2t, sendDir = DIR_T2G, recvDir = DIR_G2T)
            )
        }

        private fun generateP256KeyPair(): KeyPair {
            val kpg = KeyPairGenerator.getInstance("EC")
            kpg.initialize(ECGenParameterSpec("secp256r1"))
            return kpg.generateKeyPair()
        }

        private fun computeEcdhSecret(kp: KeyPair, peerPub: ECPublicKey): ByteArray {
            val ka = KeyAgreement.getInstance("ECDH")
            ka.init(kp.private)
            ka.doPhase(peerPub, true)
            return ka.generateSecret()
        }

        private fun deriveDirectionalKey(sharedSecret: ByteArray, salt: ByteArray, dir: String): SecretKeySpec {
            val md = MessageDigest.getInstance("SHA-256")
            md.update(sharedSecret)
            md.update(":sig-v1:".toByteArray(Charsets.UTF_8))
            md.update(salt)
            md.update(":$dir".toByteArray(Charsets.UTF_8))
            return SecretKeySpec(md.digest(), "AES")
        }

        private fun aadBytes(dir: String, seq: Long): ByteArray =
            "SIG_ENC:v1:$dir:$seq".toByteArray(Charsets.UTF_8)

        private fun encodeX963PublicKey(pub: ECPublicKey): ByteArray {
            val x = bigIntToFixed32(pub.w.affineX)
            val y = bigIntToFixed32(pub.w.affineY)
            return ByteArray(X963_KEY_BYTES).apply {
                this[0] = 0x04
                System.arraycopy(x, 0, this, 1, 32)
                System.arraycopy(y, 0, this, 33, 32)
            }
        }

        private fun decodeX963PublicKey(base64: String): ECPublicKey {
            val raw = Base64.getDecoder().decode(base64.trim())
            require(raw.size == X963_KEY_BYTES && raw[0] == 0x04.toByte()) {
                "Invalid uncompressed P-256 public key"
            }
            val x = BigInteger(1, raw.copyOfRange(1, 33))
            val y = BigInteger(1, raw.copyOfRange(33, 65))
            val spec = ECPublicKeySpec(ECPoint(x, y), p256Spec)
            return KeyFactory.getInstance("EC").generatePublic(spec) as ECPublicKey
        }

        private fun bigIntToFixed32(value: BigInteger): ByteArray {
            val raw = value.toByteArray()
            val out = ByteArray(32)
            if (raw.size <= 32) {
                System.arraycopy(raw, 0, out, 32 - raw.size, raw.size)
            } else {
                System.arraycopy(raw, raw.size - 32, out, 0, 32)
            }
            return out
        }
    }
}
