import Foundation
import CryptoKit

/// Application-layer WebSocket signaling encryption (SIG_ENC v1).
///
/// Mirrors Android's `SignalingCipher.kt` byte-for-byte:
/// - Ephemeral ECDH P-256 key agreement using 65-byte uncompressed ANSI X9.63 public keys
/// - Directional AES-256-GCM keys derived via SHA-256(shared || ":sig-v1:" || salt || ":<dir>")
/// - Per-message random 96-bit GCM nonce + AAD ("SIG_ENC:v1:<dir>:<sigSeq>")
/// - Strictly monotonic sequence replay protection checked after GCM verification.
final class SignalingCipher {
    static let dirG2T = "g2t"
    static let dirT2G = "t2g"

    private let sendKey: SymmetricKey
    private let recvKey: SymmetricKey
    private let sendDir: String
    private let recvDir: String
    private let lock = NSLock()
    private var sendSeq: Int64 = 0
    private var lastRecvSeq: Int64 = -1

    let clientPublicKeyB64: String

    private init(sendKey: SymmetricKey, recvKey: SymmetricKey, sendDir: String, recvDir: String, clientPublicKeyB64: String) {
        self.sendKey = sendKey
        self.recvKey = recvKey
        self.sendDir = sendDir
        self.recvDir = recvDir
        self.clientPublicKeyB64 = clientPublicKeyB64
    }

    static func acceptGatewayHandshake(gatewayPubB64: String, saltB64: String) -> SignalingCipher? {
        guard let peerPubData = Data(base64Encoded: gatewayPubB64.trimmingCharacters(in: .whitespacesAndNewlines)),
              peerPubData.count == 65,
              peerPubData.first == 0x04,
              let saltData = Data(base64Encoded: saltB64.trimmingCharacters(in: .whitespacesAndNewlines)),
              saltData.count >= 16,
              let peerPub = try? P256.KeyAgreement.PublicKey(x963Representation: peerPubData) else {
            return nil
        }

        let privateKey = P256.KeyAgreement.PrivateKey()
        guard let sharedSecret = try? privateKey.sharedSecretFromKeyAgreement(with: peerPub) else {
            return nil
        }
        let sharedBytes = sharedSecret.withUnsafeBytes { Data($0) }
        let g2t = deriveDirectionalKey(sharedSecret: sharedBytes, salt: saltData, dir: dirG2T)
        let t2g = deriveDirectionalKey(sharedSecret: sharedBytes, salt: saltData, dir: dirT2G)
        let clientPubB64 = privateKey.publicKey.x963Representation.base64EncodedString()

        return SignalingCipher(
            sendKey: t2g,
            recvKey: g2t,
            sendDir: dirT2G,
            recvDir: dirG2T,
            clientPublicKeyB64: clientPubB64
        )
    }

    func encryptEnvelope(_ innerJson: String, wrapperType: String = "SIG_ENC", includeClientPubKey: Bool = false) -> SignalingEnvelope? {
        lock.lock()
        let seq = sendSeq
        sendSeq += 1
        lock.unlock()

        let nonce = AES.GCM.Nonce()
        let aad = Data("SIG_ENC:v1:\(sendDir):\(seq)".utf8)
        guard let sealed = try? AES.GCM.seal(Data(innerJson.utf8), using: sendKey, nonce: nonce, authenticating: aad) else {
            return nil
        }

        var combined = Data(capacity: sealed.ciphertext.count + sealed.tag.count)
        combined.append(sealed.ciphertext)
        combined.append(sealed.tag)

        return SignalingEnvelope(
            type: wrapperType,
            sigPubKey: includeClientPubKey ? clientPublicKeyB64 : nil,
            sigSeq: seq,
            encNonce: Data(nonce).base64EncodedString(),
            encPayload: combined.base64EncodedString()
        )
    }

    func decryptEnvelope(_ wrapper: SignalingEnvelope) -> String? {
        guard let seq = wrapper.sigSeq, seq >= 0,
              let nonceB64 = wrapper.encNonce,
              let payloadB64 = wrapper.encPayload,
              let nonceData = Data(base64Encoded: nonceB64),
              let combined = Data(base64Encoded: payloadB64),
              nonceData.count == 12,
              combined.count >= 16 else {
            return nil
        }

        let ctEnd = combined.index(combined.endIndex, offsetBy: -16)
        let ciphertext = Data(combined[combined.startIndex..<ctEnd])
        let tag = Data(combined[ctEnd..<combined.endIndex])
        let aad = Data("SIG_ENC:v1:\(recvDir):\(seq)".utf8)

        guard let nonce = try? AES.GCM.Nonce(data: nonceData),
              let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag),
              let plain = try? AES.GCM.open(box, using: recvKey, authenticating: aad),
              let text = String(data: plain, encoding: .utf8) else {
            return nil
        }

        // Enforce strictly monotonic sequence numbers only AFTER GCM authentication succeeds
        lock.lock()
        let accepted = seq > lastRecvSeq
        if accepted {
            lastRecvSeq = seq
        }
        lock.unlock()
        return accepted ? text : nil
    }

    private static func deriveDirectionalKey(sharedSecret: Data, salt: Data, dir: String) -> SymmetricKey {
        var hasher = SHA256()
        hasher.update(data: sharedSecret)
        hasher.update(data: Data(":sig-v1:".utf8))
        hasher.update(data: salt)
        hasher.update(data: Data(":\(dir)".utf8))
        let digest = hasher.finalize()
        return SymmetricKey(data: digest)
    }
}
