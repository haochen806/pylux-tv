// SPDX-License-Identifier: LicenseRef-AGPL-3.0-only-OpenSSL
// Parsing of a hand-entered PSN Account ID (tvOS has no web view to sign in and fetch it).

import Foundation

enum PsnAccountID {
    /// Accepts either form people have at hand and returns the 8 raw bytes registration needs:
    ///  - the base64 form printed by `scripts/psn-account-id.py` / shown by other chiaki clients
    ///    (12 characters ending in "="; the padding may be omitted), or
    ///  - the plain decimal PSN user id (converted exactly like `PsnTokenManager.fetchAccountId`:
    ///    64-bit little-endian).
    static func parse(_ input: String) -> Data? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // All digits = the decimal id. (A base64 id made only of digits is a ~1-in-a-billion
        // coincidence, and guessing wrong would just produce a baffling registration failure.)
        let allDigits = text.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
        if allDigits {
            guard let value = UInt64(text) else { return nil }
            var littleEndian = value.littleEndian
            return withUnsafeBytes(of: &littleEndian) { Data($0) }
        }

        var base64 = text
        while base64.count % 4 != 0 { base64.append("=") }
        guard let data = Data(base64Encoded: base64), data.count == 8 else { return nil }
        return data
    }

    /// Canonical stored form (matches what the iOS app keeps in `SecureStore.accountId`).
    static func base64String(_ data: Data) -> String {
        data.base64EncodedString()
    }
}
