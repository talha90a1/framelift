// SPDX-License-Identifier: AGPL-3.0-only
// Activation modes and stick convention follow Veyra's GyroToStick (6f371e4).
import Foundation

struct GyroAim: Equatable {
    enum Mode: String, CaseIterable {
        case off = "Off", aim = "Hold L2", either = "Hold L2 or R2", always = "Always"
    }

    static let modeKey = "framelift.gyroAim.mode"
    static let sensitivityKey = "framelift.gyroAim.sensitivity"
    static let invertKey = "framelift.gyroAim.invertY"
    var mode: Mode = .off
    var sensitivity = 1.5
    var invertY = false

    static func stored(_ defaults: UserDefaults = .standard) -> Self {
        Self(mode: defaults.string(forKey: modeKey).flatMap(Mode.init(rawValue:)) ?? .off,
             sensitivity: defaults.object(forKey: sensitivityKey) as? Double ?? 1.5,
             invertY: defaults.bool(forKey: invertKey))
    }

    func apply(to state: inout ControllerSnapshot) {
        guard state.motionValid, sensitivity.isFinite else { return }
        switch mode {
        case .off: return
        case .aim: guard state.l2 >= 48 else { return }
        case .either: guard max(state.l2, state.r2) >= 48 else { return }
        case .always: break
        }
        let x = -Double(state.gyro.y)
        let y = Double(state.gyro.x) * (invertY ? 1 : -1)
        let speed = hypot(x, y)
        guard speed.isFinite, speed > 0.02 else { return }
        // Remove stationary sensor noise radially. Full deflection at about 120°/s at 1×.
        let gain = min(1, (speed - 0.02) * min(4, max(0.25, sensitivity)) / 2.08) * 32767 / speed
        func mix(_ stick: Int16, _ rate: Double) -> Int16 {
            Int16(clamping: Int(stick) + Int((rate * gain).rounded()))
        }
        state.rightX = mix(state.rightX, x)
        state.rightY = mix(state.rightY, y)
    }
}
