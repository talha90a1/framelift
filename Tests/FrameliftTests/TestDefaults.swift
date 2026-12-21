// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

func testDefaultsSuite() -> String {
    FileManager.default.temporaryDirectory.appending(path: "framelift-tests/\(UUID().uuidString)").path
}

func removeTestDefaults(_ suite: String) {
    UserDefaults.standard.removePersistentDomain(forName: suite)
    try? FileManager.default.removeItem(atPath: suite + ".plist")
}
