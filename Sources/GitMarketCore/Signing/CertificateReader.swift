import CryptoKit
import Foundation
import Security

/// Reads public certificate details. Never touches private keys, so it never prompts.
enum CertificateReader {
    /// The organizational unit per certificate hash. Apple puts the team identifier there.
    static func organizationalUnitsByHash() throws -> [String: String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnRef as String: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [:] }
        guard status == errSecSuccess, let certificates = result as? [SecCertificate] else {
            throw SigningIdentityError.keychainUnreadable(status)
        }

        var units: [String: String] = [:]
        for certificate in certificates {
            units[hash(of: certificate)] = organizationalUnit(of: certificate)
        }
        return units
    }

    static func hash(of certificate: SecCertificate) -> String {
        let encoded = SecCertificateCopyData(certificate) as Data
        return Insecure.SHA1.hash(data: encoded).map { String(format: "%02X", $0) }.joined()
    }

    static func organizationalUnit(of certificate: SecCertificate) -> String? {
        let subjectKey = kSecOIDX509V1SubjectName as String
        let values = SecCertificateCopyValues(certificate, [subjectKey] as CFArray, nil) as? [String: [String: Any]]
        let subject = values?[subjectKey]?[kSecPropertyKeyValue as String] as? [[String: Any]]
        let unit = subject?.first { $0[kSecPropertyKeyLabel as String] as? String == kSecOIDOrganizationalUnitName as String }
        return unit?[kSecPropertyKeyValue as String] as? String
    }
}
