// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

enum PSNAccount {
    static func decode(base64OrDecimal text: String) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) {
            guard trimmed.count <= 20, let value = UInt64(trimmed) else { return nil }
            return withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        var padded = trimmed
        while padded.count % 4 != 0 { padded.append("=") }
        guard let data = Data(base64Encoded: padded), data.count == 8 else { return nil }
        return data
    }
}
