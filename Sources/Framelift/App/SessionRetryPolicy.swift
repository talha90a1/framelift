// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

enum SessionRetryPolicy {
    static let maxRetries = 3

    /// Waits from PushFPS (remoteplay/PushRetryWait.h): the PS5 keeps a session's slot for about 20 s
    /// after it ends and refuses a new one until then (quit reason 4).
    enum Wait {
        case start
        case inUse
        case afterLive
    }

    static func wait(consoleHoldsSession: Bool, wasPlaying: Bool) -> Wait {
        if consoleHoldsSession { return .inUse }
        return wasPlaying ? .afterLive : .start
    }

    static func seconds(_ wait: Wait, retry: Int) -> TimeInterval {
        let n = min(max(retry, 1), 3)
        switch wait {
        case .start: return TimeInterval(1 << (n - 1))
        case .inUse: return TimeInterval(10 << (n - 1))
        case .afterLive: return TimeInterval(10 + 10 * n)
        }
    }

    static func consoleHoldsSession(quitReason: Int32) -> Bool {
        quitReason == QuitReason.remotePlayInUse.rawValue
    }

    enum QuitReason: Int32 {
        case none = 0, stopped, sessionRequestUnknown, sessionRequestConnectionRefused, remotePlayInUse,
            remotePlayCrash, versionMismatch, ctrlUnknown, ctrlConnectFailed, ctrlConnectionRefused,
            streamConnectionUnknown, streamRemoteDisconnected, streamRemoteShutdown, psnRegistFailed
    }

    static func isTransient(quitReason: Int32, ourSessionLikely: Bool = false) -> Bool {
        switch QuitReason(rawValue: quitReason) {
        case .sessionRequestUnknown, .remotePlayCrash, .ctrlUnknown, .ctrlConnectFailed,
            .streamConnectionUnknown, .streamRemoteDisconnected:
            true
        case .remotePlayInUse:
            ourSessionLikely
        default:
            false
        }
    }

    static func isTransient(failureCode: Int32) -> Bool {
        switch failureCode {
        case -2001, -1100, -1101, -1203 ... -1200, -1300, -1301: false
        default: true
        }
    }
}
