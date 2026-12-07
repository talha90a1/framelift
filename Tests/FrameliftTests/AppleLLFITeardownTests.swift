// SPDX-License-Identifier: AGPL-3.0-only
import CoreVideo
import Darwin
import Foundation
import Testing
@testable import Framelift

struct AppleLLFITeardownTests {
    @Test(.enabled(if: AppleLLFIInterpolator.isSupported))
    func releasesInterpolatorFromVideoToolboxCompletion() throws {
        let frame = try #require(
            OfflineFrameGenHarness.makeBuffer(Data(repeating: 128, count: 1280 * 720 * 3 / 2), w: 1280, h: 720))
        let owner = Owner()
        CVBufferSetAttachment(frame, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(frame, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        owner.prepare(frame)

        let timeout = Date().addingTimeInterval(12)
        while !owner.isReady(frame), Date() < timeout {
            Thread.sleep(forTimeInterval: 0.01)
        }
        try #require(owner.isReady(frame))

        let submitted = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        owner.submit(frame, submitted: submitted, finished: finished)
        submitted.signal()

        try #require(finished.wait(timeout: .now() + 8) == .success)
        #expect(owner.releasedAfterSubmission)
        if owner.producedFrame {
            #expect(owner.preservedColourTags)
        } else {
            // A virtual GPU can accept a session and fail processing. Teardown must still finish.
            #expect(owner.processingError != nil)
            print("VideoToolbox produced no frame: \(owner.processingError ?? "unknown error"); colour check unavailable")
            var virtualMachine: Int32 = 0
            var size = MemoryLayout.size(ofValue: virtualMachine)
            let status = sysctlbyname("kern.hv_vmm_present", &virtualMachine, &size, nil, 0)
            #expect(status == 0 && virtualMachine == 1, "A physical Mac must produce an interpolated frame")
            #expect(ProcessInfo.processInfo.environment["FRAMELIFT_REQUIRE_LLFI_OUTPUT"] != "1")
        }
    }

    private final class Owner {
        private var interpolator: AppleLLFIInterpolator? = AppleLLFIInterpolator(keepWarm: true)
        private(set) var releasedAfterSubmission = false
        private(set) var preservedColourTags = false
        private(set) var producedFrame = false
        private(set) var processingError: String?

        func prepare(_ frame: CVPixelBuffer) {
            interpolator?.prepare(width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame))
        }

        func isReady(_ frame: CVPixelBuffer) -> Bool {
            interpolator?.isReady(for: frame) == true
        }

        func submit(_ frame: CVPixelBuffer, submitted: DispatchSemaphore, finished: DispatchSemaphore) {
            interpolator?.interpolate(previous: frame, current: frame) { result in
                self.producedFrame = !result.frames.isEmpty
                self.processingError = result.error
                self.preservedColourTags = result.frames.first.map { ColourTags.read($0) == ColourTags.read(frame) } ?? false
                self.releasedAfterSubmission = submitted.wait(timeout: .now() + 2) == .success
                self.interpolator = nil
                finished.signal()
            }
        }
    }
}
