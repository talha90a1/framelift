// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import FrameliftCore

enum BridgeInterop {
    static let initResult: Int32 = vr_init()

    static func run<T>(_ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: body()) }
        }
    }

    static func data<T>(of tuple: T) -> Data {
        withUnsafeBytes(of: tuple) { Data($0) }
    }

    static func string<T>(of tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    static func fill<T>(_ tuple: inout T, with data: Data) {
        withUnsafeMutableBytes(of: &tuple) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            data.prefix(raw.count).withUnsafeBytes { raw.copyMemory(from: $0) }
        }
    }

    static func wipe<T>(_ value: inout T) {
        _ = withUnsafeMutableBytes(of: &value) { $0.initializeMemory(as: UInt8.self, repeating: 0) }
    }

    static func credentials(_ c: ConsoleCredentials) -> VRCredentials {
        var out = VRCredentials()
        fill(&out.account_id, with: c.accountID)
        fill(&out.regist_key, with: c.registKey)
        fill(&out.morning, with: c.morning)
        return out
    }

    static func credentials(_ c: VRCredentials) -> ConsoleCredentials {
        ConsoleCredentials(accountID: data(of: c.account_id), registKey: data(of: c.regist_key), morning: data(of: c.morning))
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }
}
