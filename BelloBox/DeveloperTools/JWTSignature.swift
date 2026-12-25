import CryptoKit
import Foundation
import Security

/// Checks a token against a key the person enters. Nothing is looked up or
/// kept: no key server, no keychain.
enum JWTSignature {
    enum Outcome: Equatable {
        /// The signature belongs to this header and payload.
        case valid(String)
        case mismatch(String)
        /// The key cannot answer the question; says what would.
        case unusable(String)
    }

    static func check(token: String, header: JSONObject, key: String) -> Outcome {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return .unusable("A signed token has three parts.") }
        guard case .string(let algorithm)? = header["alg"] else { return .unusable("The header names no algorithm (alg), so there is nothing to check against.") }
        guard algorithm.lowercased() != "none" else { return .unusable("This token says it is not signed (alg: none). Anyone can write one like it.") }
        guard !parts[2].isEmpty, let signature = data(base64URL: String(parts[2])) else { return .unusable("The token has no readable signature.") }
        let signed = Data((parts[0] + "." + parts[1]).utf8), trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= 100_000 else { return .unusable("Use a key of up to 100 KB.") }
        var keyID: String?
        if case .string(let id)? = header["kid"] { keyID = id }
        do {
            switch algorithm {
            case "HS256", "HS384", "HS512": return try symmetric(algorithm, key: key, signed: signed, signature: signature)
            case "RS256", "RS384", "RS512", "PS256", "PS384", "PS512", "ES256", "ES384", "ES512", "EdDSA", "Ed25519":
                let (kind, bytes) = try publicKey(trimmed, algorithm: algorithm, keyID: keyID)
                let isValid = try verify(algorithm, kind: kind, key: bytes, signed: signed, signature: signature)
                return isValid ? .valid(algorithm) : .mismatch("The \(algorithm) signature was not made with this key, or the token was changed.")
            default: return .unusable("Bello Box cannot check \(algorithm) signatures. It knows HS, RS, PS and ES 256–512, and EdDSA.")
            }
        } catch { return .unusable(error.localizedDescription) }
    }

    // MARK: Shared secrets

    private static func symmetric(_ algorithm: String, key: String, signed: Data, signature: Data) throws -> Outcome {
        guard !key.contains("-----BEGIN ") else { return .unusable("\(algorithm) uses a shared secret. This is a key file for RS, PS or ES tokens.") }
        func matches(_ secret: Data) -> Bool {
            let secret = SymmetricKey(data: secret)
            switch algorithm {
            case "HS256": return HMAC<SHA256>.isValidAuthenticationCode(signature, authenticating: signed, using: secret)
            case "HS384": return HMAC<SHA384>.isValidAuthenticationCode(signature, authenticating: signed, using: secret)
            default: return HMAC<SHA512>.isValidAuthenticationCode(signature, authenticating: signed, using: secret)
            }
        }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .object(let object)? = try? DeveloperJSON.parse(trimmed), case .string(let encoded)? = object["k"], let secret = data(base64URL: encoded) {
            return matches(secret) ? .valid("\(algorithm) · key from JWK") : .mismatch("The token was signed with another secret, or was changed.")
        }
        // Secrets are kept as plain text or as Base64; only the right reading can match.
        if matches(Data(key.utf8)) || matches(Data(trimmed.utf8)) { return .valid(algorithm) }
        if let decoded = data(base64URL: trimmed), !decoded.isEmpty, matches(decoded) { return .valid("\(algorithm) · secret read as Base64") }
        return .mismatch("The token was signed with another secret, or was changed.")
    }

    // MARK: Public keys

    private enum Kind { case rsa, curve, edwards }

    /// RSA keys come back as PKCS #1, curve keys as X9.63, Ed25519 keys as 32 bytes.
    private static func publicKey(_ text: String, algorithm: String, keyID: String?) throws -> (Kind, Data) {
        let kind: Kind = algorithm.hasPrefix("E") ? (algorithm.hasPrefix("ES") ? .curve : .edwards) : .rsa
        let name = kind == .rsa ? "an RSA" : kind == .curve ? "an elliptic-curve" : "an Ed25519"
        if text.hasPrefix("{") {
            guard case .object(let object) = try DeveloperJSON.parse(text) else { throw UtilityError("The key is not a JSON object.") }
            let type = kind == .rsa ? "RSA" : kind == .curve ? "EC" : "OKP"
            var candidates = [object]
            if case .array(let keys)? = object["keys"] { candidates = keys.compactMap { if case .object(let key) = $0 { return key }; return nil } }
            func value(_ key: JSONObject, _ name: String) -> String? { if case .string(let value)? = key[name] { return value }; return nil }
            let ofType = candidates.filter { value($0, "kty") == type }
            guard let chosen = ofType.first(where: { keyID != nil && value($0, "kid") == keyID }) ?? (ofType.count == 1 ? ofType.first : nil) else {
                throw UtilityError(ofType.isEmpty ? "\(algorithm) needs \(name) key; there is none here." : "None of these keys has the token's key ID\(keyID.map { " (\($0))" } ?? "").")
            }
            func bytes(_ name: String) throws -> Data {
                guard let text = value(chosen, name), let data = data(base64URL: text) else { throw UtilityError("The key has no readable “\(name)” value.") }
                return data
            }
            switch kind {
            case .rsa:
                func integer(_ data: Data) -> Data { let plain = Data(data.drop { $0 == 0 }); return der(0x02, (plain.first ?? 0) >= 0x80 || plain.isEmpty ? Data([0]) + plain : plain) }
                return (.rsa, der(0x30, integer(try bytes("n")) + integer(try bytes("e"))))
            case .curve:
                let width = algorithm == "ES256" ? 32 : algorithm == "ES384" ? 48 : 66
                func padded(_ data: Data) -> Data { Data(repeating: 0, count: max(0, width - data.count)) + data }
                return (.curve, Data([4]) + padded(try bytes("x")) + padded(try bytes("y")))
            case .edwards: return (.edwards, try bytes("x"))
            }
        }
        guard let match = text.range(of: #"-----BEGIN ([A-Z0-9 ]+)-----"#, options: .regularExpression) else {
            throw UtilityError("\(algorithm) tokens are checked with a public key. Paste it as PEM (-----BEGIN PUBLIC KEY-----), a certificate, or JWK.")
        }
        let label = text[match].dropFirst(11).dropLast(5)
        guard !label.contains("PRIVATE") else { throw UtilityError("This is a private key. Checking a signature only needs the public key.") }
        // A single-line field may have turned the line breaks into spaces.
        let body = text[match.upperBound...].components(separatedBy: "-----END").first ?? ""
        guard let encoded = Data(base64Encoded: body.filter { !$0.isWhitespace }) else { throw UtilityError("The key is damaged: its text is not valid Base64.") }
        if label == "RSA PUBLIC KEY" {
            guard kind == .rsa else { throw UtilityError("\(algorithm) needs \(name) key; this is an RSA key.") }
            return (.rsa, encoded)
        }
        if label.contains("CERTIFICATE") {
            guard let certificate = SecCertificateCreateWithData(nil, encoded as CFData), let key = SecCertificateCopyKey(certificate),
                  let bytes = SecKeyCopyExternalRepresentation(key, nil) as Data?,
                  let type = (SecKeyCopyAttributes(key) as? [CFString: Any])?[kSecAttrKeyType] as? String else { throw UtilityError("The certificate cannot be read.") }
            guard (type == kSecAttrKeyTypeRSA as String) == (kind == .rsa) else { throw UtilityError("\(algorithm) needs \(name) key; this certificate has another kind.") }
            return (kind, bytes)
        }
        // SubjectPublicKeyInfo: SEQUENCE { SEQUENCE { OID, … }, BIT STRING { key } }
        var reader = DERReader(encoded)
        guard var outer = reader.read(0x30).map(DERReader.init), let details = outer.read(0x30), let bits = outer.read(0x03), bits.first == 0 else { throw UtilityError("The key is damaged or of an unknown kind.") }
        let key = Data(bits.dropFirst())
        let found: Kind? = details.starts(with: [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01]) ? .rsa : details.starts(with: [0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]) ? .curve : details.starts(with: [0x06, 0x03, 0x2B, 0x65, 0x70]) ? .edwards : nil
        guard found == kind else { throw UtilityError("\(algorithm) needs \(name) key; this one is of another kind.") }
        return (kind, key)
    }

    private static func verify(_ algorithm: String, kind: Kind, key: Data, signed: Data, signature: Data) throws -> Bool {
        let wrongCurve = UtilityError("\(algorithm) needs a key on another curve.")
        switch algorithm {
        case "ES256":
            guard let key = try? P256.Signing.PublicKey(x963Representation: key) else { throw wrongCurve }
            return (try? P256.Signing.ECDSASignature(rawRepresentation: signature)).map { key.isValidSignature($0, for: signed) } ?? false
        case "ES384":
            guard let key = try? P384.Signing.PublicKey(x963Representation: key) else { throw wrongCurve }
            return (try? P384.Signing.ECDSASignature(rawRepresentation: signature)).map { key.isValidSignature($0, for: signed) } ?? false
        case "ES512":
            guard let key = try? P521.Signing.PublicKey(x963Representation: key) else { throw wrongCurve }
            return (try? P521.Signing.ECDSASignature(rawRepresentation: signature)).map { key.isValidSignature($0, for: signed) } ?? false
        case "EdDSA", "Ed25519":
            guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else { throw UtilityError("This is not an Ed25519 public key.") }
            return key.isValidSignature(signature, for: signed)
        default:
            let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
            guard let key = SecKeyCreateWithData(key as CFData, attributes, nil) else { throw UtilityError("The RSA key cannot be read.") }
            let algorithms: [String: SecKeyAlgorithm] = ["RS256": .rsaSignatureMessagePKCS1v15SHA256, "RS384": .rsaSignatureMessagePKCS1v15SHA384, "RS512": .rsaSignatureMessagePKCS1v15SHA512,
                                                         "PS256": .rsaSignatureMessagePSSSHA256, "PS384": .rsaSignatureMessagePSSSHA384, "PS512": .rsaSignatureMessagePSSSHA512]
            return SecKeyVerifySignature(key, algorithms[algorithm]!, signed as CFData, signature as CFData, nil)
        }
    }

    // MARK: Bytes

    static func data(base64URL text: String) -> Data? {
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: "=", with: "")
        guard plain.utf8.count % 4 != 1 else { return nil }
        return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.utf8.count % 4) % 4))
    }
    private static func der(_ tag: UInt8, _ content: Data) -> Data {
        guard content.count >= 128 else { return Data([tag, UInt8(content.count)]) + content }
        var length: [UInt8] = [], rest = content.count
        while rest > 0 { length.insert(UInt8(rest & 255), at: 0); rest >>= 8 }
        return Data([tag, 0x80 | UInt8(length.count)] + length) + content
    }
    private struct DERReader {
        private let bytes: [UInt8]
        private var index = 0
        init(_ data: Data) { bytes = Array(data) }
        mutating func read(_ tag: UInt8) -> Data? {
            guard index + 2 <= bytes.count, bytes[index] == tag else { return nil }
            var length = Int(bytes[index + 1]), start = index + 2
            if length >= 0x80 {
                let count = length & 0x7F
                guard (1...4).contains(count), start + count <= bytes.count else { return nil }
                length = bytes[start..<start + count].reduce(0) { $0 << 8 | Int($1) }
                start += count
            }
            guard length <= bytes.count - start else { return nil }
            index = start + length
            return Data(bytes[start..<index])
        }
    }
}
