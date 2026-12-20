import CryptoKit
import Foundation
import Security

enum CertificatePinning {
    static func isValidPinFormat(_ pin: String) -> Bool {
        guard pin.count == 64 else { return false }
        return pin.allSatisfy { ch in
            (ch >= "0" && ch <= "9") || (ch >= "a" && ch <= "f")
        }
    }

    static func leafCertificateSHA256Hex(from trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            return nil
        }
        let derData = SecCertificateCopyData(leaf) as Data
        let digest = SHA256.hash(data: derData)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func evaluate(
        challenge: URLAuthenticationChallenge,
        expectedPin: String,
        expectedHost: String? = nil
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = space.serverTrust else {
            return (.performDefaultHandling, nil)
        }

        let normalizedPin = expectedPin.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedPin.isEmpty {
            return (.performDefaultHandling, nil)
        }

        if let expectedHost = expectedHost, !expectedHost.isEmpty {
            if space.host.lowercased() != expectedHost.lowercased() {
                return (.performDefaultHandling, nil)
            }
        }

        guard isValidPinFormat(normalizedPin),
              let actualHex = leafCertificateSHA256Hex(from: serverTrust),
              actualHex == normalizedPin else {
            return (.cancelAuthenticationChallenge, nil)
        }

        return (.useCredential, URLCredential(trust: serverTrust))
    }
}
