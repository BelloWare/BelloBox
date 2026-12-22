import Foundation
import Security
import CryptoKit

enum CertificateTool {
    static func inspect(_ input: String, now: Date = Date()) throws -> WorkbenchResult {
        guard !input.contains("PRIVATE KEY") else { throw UtilityError("Paste public PEM certificates only. Private keys are not inspected.") }
        let begin = "-----BEGIN CERTIFICATE-----", end = "-----END CERTIFICATE-----"
        var remaining = input.trimmingCharacters(in: .whitespacesAndNewlines), certificates: [String] = [], expiries: [Date] = []
        while !remaining.isEmpty {
            try Task.checkCancellation()
            guard certificates.count < 10, remaining.hasPrefix(begin), let closing = remaining.range(of: end) else { throw UtilityError("Paste up to 10 complete PEM certificate blocks, without extra text.") }
            let payload = remaining.dropFirst(begin.count)[..<closing.lowerBound].filter { !$0.isWhitespace }
            guard payload.utf8.count <= 90_000, let data = Data(base64Encoded: String(payload)), data.count <= 65_536,
                  let certificate = SecCertificateCreateWithData(nil, data as CFData) else { throw UtilityError("Invalid certificate. Each PEM block must contain an X.509 certificate of at most 64 KB.") }
            let (text, end) = describe(certificate, data: data, now: now)
            if let end { expiries.append(end) }
            certificates.append(certificates.isEmpty && !remaining[closing.upperBound...].contains(begin) ? text : "Certificate \(certificates.count + 1)\n" + text)
            remaining = String(remaining[closing.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !certificates.isEmpty else { throw UtilityError("Paste a PEM certificate or load the example.") }
        var status = certificates.count == 1 ? "" : "\(certificates.count) certificates · "
        if let first = expiries.min() { status += (certificates.count == 1 ? "" : "first ") + remainingTime(until: first, now: now) + " · " }
        return .init(text: certificates.joined(separator: "\n\n────────\n\n") + "\n\nRead on this Mac only. Whether the certificate is trusted, revoked, or right for a site is not checked.", status: status.prefix(1).uppercased() + status.dropFirst() + "trust not checked")
    }

    static func remainingTime(until end: Date, now: Date) -> String {
        end <= now ? "expired \(DeveloperTime.roughly(now.timeIntervalSince(end))) ago" : "expires in \(DeveloperTime.roughly(end.timeIntervalSince(now)))"
    }

    /// What people open a certificate for comes first: how long it lasts, the
    /// names it covers and who issued it. Every other field follows.
    private static func describe(_ certificate: SecCertificate, data: Data, now: Date) -> (String, Date?) {
        var error: Unmanaged<CFError>?
        let fields = SecCertificateCopyValues(certificate, nil, &error) as? [String: Any] ?? [:]
        error?.release()
        func value(_ key: CFString) -> Any? { (fields[key as String] as? [String: Any])?[kSecPropertyKeyValue as String] }
        func date(_ key: CFString) -> Date? { (value(key) as? NSNumber).map { Date(timeIntervalSinceReferenceDate: $0.doubleValue) } }
        func parts(_ key: CFString) -> [(label: String, value: Any)] {
            (value(key) as? [[String: Any]] ?? []).compactMap { part in
                part[kSecPropertyKeyValue as String].map { (part[kSecPropertyKeyLabel as String] as? String ?? "", $0) }
            }
        }
        func name(_ key: CFString) -> String {
            let parts = parts(key)
            // Common name, organisation, unit, place: the order people read them in.
            let order = ["2.5.4.3", "2.5.4.10", "2.5.4.11", "2.5.4.7", "2.5.4.8", "2.5.4.6"]
            return (order.flatMap { oid in parts.filter { $0.label == oid } } + parts.filter { !order.contains($0.label) })
                .map { order.contains($0.label) ? "\($0.value)" : "\(names[$0.label] ?? $0.label) \($0.value)" }.joined(separator: ", ")
        }
        func algorithm(_ key: CFString) -> String? {
            parts(key).first.map { "\($0.value)" }.map { names[$0] ?? $0 }
        }
        let iso = ISO8601DateFormatter()
        let starts = date(kSecOIDX509V1ValidityNotBefore), ends = date(kSecOIDX509V1ValidityNotAfter)
        let subject = name(kSecOIDX509V1SubjectName), issuer = name(kSecOIDX509V1IssuerName)

        var lines = [(SecCertificateCopySubjectSummary(certificate) as String?) ?? "Unnamed certificate"]
        if let starts, starts > now {
            lines.append("Not valid yet: starts in \(DeveloperTime.roughly(starts.timeIntervalSince(now)))")
        } else if let ends {
            let remaining = remainingTime(until: ends, now: now)
            lines.append(remaining.prefix(1).uppercased() + remaining.dropFirst())
        }
        lines.append("")
        func add(_ label: String, _ text: String?) {
            guard let text, !text.isEmpty else { return }
            lines.append(label.padding(toLength: 13, withPad: " ", startingAt: 0) + text)
        }
        add("Valid from", starts.map(iso.string(from:)))
        add("Valid until", ends.map(iso.string(from:)))
        let covered = parts(kSecOIDSubjectAltName).filter { $0.label != "Critical" }.map { $0.label == "DNS Name" ? "\($0.value)" : "\($0.label) \($0.value)" }
        for (index, item) in covered.enumerated() { add(index == 0 ? "Names" : "", item) }
        add("Issued to", subject)
        add("Issued by", issuer == subject && !issuer.isEmpty ? "itself (issuer and subject match)" : issuer)
        let bits = SecCertificateCopyKey(certificate).flatMap { SecKeyCopyAttributes($0) as? [String: Any] }?[kSecAttrKeySizeInBits as String] as? Int
        add("Key", [algorithm(kSecOIDX509V1SubjectPublicKeyAlgorithm), bits.map { "\($0) bits" }].compactMap { $0 }.joined(separator: ", "))
        add("Signature", algorithm(kSecOIDX509V1SignatureAlgorithm))
        add("Used for", purposes(value(kSecOIDKeyUsage), value(kSecOIDExtendedKeyUsage)).joined(separator: ", "))
        add("Serial", (SecCertificateCopySerialNumberData(certificate, nil) as Data?).map { hex($0) })
        add("SHA-256", hex(SHA256.hash(data: data), separator: ":"))
        add("SHA-1", hex(Insecure.SHA1.hash(data: data), separator: ":"))
        add("Size", counted(data.count, "byte"))

        guard !fields.isEmpty else { return (lines.joined(separator: "\n") + "\n\nmacOS could not read the other fields.", ends) }
        let shown: Set<String> = Set([kSecOIDX509V1ValidityNotBefore, kSecOIDX509V1ValidityNotAfter, kSecOIDX509V1SubjectName, kSecOIDX509V1IssuerName,
                                      kSecOIDX509V1SubjectPublicKeyAlgorithm, kSecOIDX509V1SignatureAlgorithm, kSecOIDX509V1SerialNumber,
                                      kSecOIDSubjectAltName, kSecOIDKeyUsage, kSecOIDExtendedKeyUsage, kSecOIDInvalidityDate].map { $0 as String }
                                     + ["CN", "DNSNAMES", "Fingerprints", "2.5.4.3"])
        var budget = 2_000, details: [String] = []
        func detail(_ value: Any, depth: Int) {
            budget -= 1
            guard budget >= 0, depth <= 16 else { if budget == -1 { details.append("Additional nested details omitted.") }; return }
            let indent = String(repeating: "  ", count: depth)
            if let array = value as? [Any] { return array.forEach { detail($0, depth: depth) } }
            guard let field = value as? [String: Any] else {
                return details.append(indent + ((value as? Data).map { hex($0) } ?? "\(value)"))
            }
            let raw = field[kSecPropertyKeyLabel as String] as? String ?? "Value", label = names[raw] ?? raw
            guard let item = field[kSecPropertyKeyValue as String] else { return }
            if let seconds = item as? NSNumber, field[kSecPropertyKeyType as String] as? String == kSecPropertyTypeDate as String {
                details.append(indent + label + ": " + iso.string(from: Date(timeIntervalSinceReferenceDate: seconds.doubleValue)))
            } else if item is [Any] || item is [String: Any] {
                details.append(indent + label + ":"); detail(item, depth: depth + 1)
            } else if let bytes = item as? Data {
                details.append(indent + label + ": " + hex(bytes))
            } else {
                details.append(indent + label + ": " + (names["\(item)"] ?? "\(item)"))
            }
        }
        // The long key and signature bytes go last.
        let bulky = [kSecOIDX509V1SubjectPublicKey as String, kSecOIDX509V1Signature as String]
        for key in fields.keys.filter({ !shown.contains($0) && !bulky.contains($0) }).sorted() + bulky { if let field = fields[key] { detail(field, depth: 0) } }
        return ((lines + ["", "Other fields"] + details).joined(separator: "\n"), ends)
    }

    private static func hex(_ bytes: some Sequence<UInt8>, separator: String = "") -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: separator)
    }

    private static func purposes(_ usage: Any?, _ extended: Any?) -> [String] {
        let bits = (usage as? NSNumber)?.int64Value ?? 0
        let flags = ["digital signature", "non-repudiation", "key encipherment", "data encipherment", "key agreement", "signing certificates", "signing revocation lists"]
        // 0x7FFFFFFF is what macOS reports for "any use"; naming every flag would say less.
        let usages = bits & 0x7FFF_FFFF == 0x7FFF_FFFF ? [] : flags.enumerated().filter { bits & (1 << $0.offset) != 0 }.map(\.element)
        let kinds = (extended as? [Any] ?? []).map { item -> String in
            guard let data = item as? Data else { return names["\(item)"] ?? "\(item)" }
            let id = objectIdentifier(data)
            return names[id] ?? id
        }
        return kinds + usages
    }

    /// Turns the DER bytes of an object identifier into its dotted form.
    static func objectIdentifier(_ data: Data) -> String {
        var numbers: [UInt64] = [], current: UInt64 = 0
        for byte in data {
            guard current < 1 << 56 else { return hex(data) }
            current = current << 7 | UInt64(byte & 0x7F)
            if byte & 0x80 == 0 { numbers.append(current); current = 0 }
        }
        guard let first = numbers.first else { return hex(data) }
        let root = min(first / 40, 2)
        return ([root, first - root * 40] + numbers.dropFirst()).map(String.init).joined(separator: ".")
    }

    private static let names: [String: String] = [
        "2.5.4.3": "Common name", "2.5.4.5": "Serial number", "2.5.4.6": "Country", "2.5.4.7": "City", "2.5.4.8": "State", "2.5.4.9": "Street",
        "2.5.4.10": "Organization", "2.5.4.11": "Unit", "2.5.4.15": "Business category", "2.5.4.17": "Postal code", "2.5.4.97": "Organization ID",
        "1.2.840.113549.1.9.1": "Email", "0.9.2342.19200300.100.1.1": "User ID", "0.9.2342.19200300.100.1.25": "Domain part",
        "1.3.6.1.4.1.311.60.2.1.2": "Registered state", "1.3.6.1.4.1.311.60.2.1.3": "Registered country",
        "1.2.840.113549.1.1.1": "RSA", "1.2.840.10045.2.1": "Elliptic curve", "1.3.101.112": "Ed25519", "1.3.101.113": "Ed448",
        "1.2.840.113549.1.1.5": "SHA-1 with RSA", "1.2.840.113549.1.1.10": "RSA-PSS", "1.2.840.113549.1.1.11": "SHA-256 with RSA",
        "1.2.840.113549.1.1.12": "SHA-384 with RSA", "1.2.840.113549.1.1.13": "SHA-512 with RSA",
        "1.2.840.10045.4.3.2": "ECDSA with SHA-256", "1.2.840.10045.4.3.3": "ECDSA with SHA-384", "1.2.840.10045.4.3.4": "ECDSA with SHA-512",
        "2.5.29.14": "Subject key ID", "2.5.29.19": "Basic constraints", "2.5.29.30": "Name constraints", "2.5.29.31": "Revocation list",
        "2.5.29.32": "Certificate policies", "2.5.29.35": "Authority key ID", "1.3.6.1.5.5.7.1.1": "Authority information",
        "1.3.6.1.4.1.11129.2.4.2": "Certificate Transparency", "1.3.6.1.5.5.7.48.1": "OCSP", "1.3.6.1.5.5.7.48.2": "Issuer certificate",
        "2.23.140.1.2.1": "Domain validated", "2.23.140.1.2.2": "Organization validated", "2.23.140.1.1": "Extended validation",
        "1.3.6.1.5.5.7.3.1": "TLS server", "1.3.6.1.5.5.7.3.2": "TLS client", "1.3.6.1.5.5.7.3.3": "code signing", "1.3.6.1.5.5.7.3.4": "email",
        "1.3.6.1.5.5.7.3.8": "time stamping", "1.3.6.1.5.5.7.3.9": "OCSP signing", "2.5.29.37.0": "any purpose",
    ]
}
