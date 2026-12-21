// SPDX-License-Identifier: AGPL-3.0-only
import Testing
@testable import Framelift

struct GyroAimTests {
    @Test func activationAndNoise() {
        var s = ControllerSnapshot()
        s.gyro = SIMD3(1, 1, 0)
        GyroAim(mode: .always).apply(to: &s)
        #expect(s.rightX == 0)
        s.motionValid = true
        s.r2 = 255
        GyroAim().apply(to: &s)
        GyroAim(mode: .aim).apply(to: &s)
        #expect(s.rightX == 0)
        GyroAim(mode: .either).apply(to: &s)
        #expect(s.rightX < 0 && s.rightY < 0)
        let x = s.rightX
        for value: Float in [.nan, .infinity, 0.01] {
            s.gyro = SIMD3(0, value, 0)
            GyroAim(mode: .always).apply(to: &s)
            #expect(s.rightX == x)
        }
    }

    @Test func mixesWithStickAfterRemapping() {
        var mapping = ControllerMapping()
        mapping.enabled = true
        mapping[.cross] = .l2
        var s = ControllerSnapshot()
        s.buttons = .cross
        s.motionValid = true
        s.rightX = -30000
        s.gyro = SIMD3(1, 2, 0)
        var out = mapping.apply(s)
        GyroAim(mode: .aim, invertY: true).apply(to: &out)
        #expect(out.rightX == .min && out.rightY > 0)
        #expect(out.gyro == s.gyro)
    }
}
