// SPDX-License-Identifier: AGPL-3.0-only
import CoreGraphics
import CoreVideo
import Foundation

enum ColourMode: String, CaseIterable, Identifiable, Sendable {
    case automatic
    case bt1886
    case sRGB
    case legacy709

    var id: String { rawValue }
    static let defaultsKey = "framelift.colour.v1"

    static func stored(_ defaults: UserDefaults = .standard) -> ColourMode {
        defaults.string(forKey: defaultsKey).flatMap(ColourMode.init(rawValue:)) ?? .automatic
    }
}

struct ColourTags: Equatable, Sendable {
    var matrix: String?
    var primaries: String?
    var transfer: String?
    var fullRange: Bool
    var chromaLocation: String? = nil

    static let untagged = ColourTags(matrix: nil, primaries: nil, transfer: nil, fullRange: false)

    static func read(_ buffer: CVPixelBuffer) -> ColourTags {
        func tag(_ key: CFString) -> String? {
            CVBufferCopyAttachment(buffer, key, nil) as? String
        }
        let format = CVPixelBufferGetPixelFormatType(buffer)
        return ColourTags(
            matrix: tag(kCVImageBufferYCbCrMatrixKey),
            primaries: tag(kCVImageBufferColorPrimariesKey),
            transfer: tag(kCVImageBufferTransferFunctionKey),
            fullRange: format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                || format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
            chromaLocation: tag(kCVImageBufferChromaLocationTopFieldKey))
    }

    var summary: String {
        "matrix=\(matrix ?? "none") primaries=\(primaries ?? "none") transfer=\(transfer ?? "none") range=\(fullRange ? "full" : "video") chroma=\(chromaLocation ?? "none")"
    }
}

enum YCbCrMatrix: String, Sendable {
    case bt601 = "BT.601", bt709 = "BT.709", bt2020 = "BT.2020"

    var weights: (kr: Double, kb: Double) {
        switch self {
        case .bt601: (0.299, 0.114)
        case .bt709: (0.2126, 0.0722)
        case .bt2020: (0.2627, 0.0593)
        }
    }
}

enum ColourPrimaries: String, Sendable {
    case bt709 = "709", p3 = "P3", bt2020 = "2020"
}

enum LayerCurve: String, Sendable {
    case sRGB
    case gamma24 = "gamma 2.4"
    case camera709 = "709 camera"
}

struct LayerColourSpace: Equatable, Sendable {
    var primaries: ColourPrimaries
    var curve: LayerCurve

    static let sRGB = LayerColourSpace(primaries: .bt709, curve: .sRGB)

    var summary: String { "\(primaries.rawValue) primaries, \(curve.rawValue)" }

    func makeColorSpace() -> CGColorSpace? {
        switch (primaries, curve) {
        case (.bt709, .sRGB): return CGColorSpace(name: CGColorSpace.sRGB)
        case (.bt709, .camera709): return CGColorSpace(name: CGColorSpace.itur_709)
        case (.p3, .sRGB), (.p3, .camera709): return CGColorSpace(name: CGColorSpace.displayP3)
        case (.bt2020, .sRGB): return CGColorSpace(name: CGColorSpace.itur_2020_sRGBGamma)
        case (.bt2020, .camera709): return CGColorSpace(name: CGColorSpace.itur_2020)
        case (_, .gamma24): return Self.calibrated(primaries, gamma: 2.4)
        }
    }

    private static func calibrated(_ primaries: ColourPrimaries, gamma: CGFloat) -> CGColorSpace? {
        let white: [CGFloat] = [0.95047, 1.0, 1.08883]
        let black: [CGFloat] = [0, 0, 0]
        let g: [CGFloat] = [gamma, gamma, gamma]
        let m: [CGFloat]
        switch primaries {
        case .bt709: m = [0.4124, 0.2126, 0.0193, 0.3576, 0.7152, 0.1192, 0.1805, 0.0722, 0.9505]
        case .p3: m = [0.4866, 0.2290, 0.0000, 0.2657, 0.6917, 0.0451, 0.1982, 0.0793, 1.0439]
        case .bt2020: m = [0.6370, 0.2627, 0.0000, 0.1446, 0.6780, 0.0281, 0.1689, 0.0593, 1.0610]
        }
        return CGColorSpace(calibratedRGBWhitePoint: white, blackPoint: black, gamma: g, matrix: m)
    }
}

struct PresentColourConstants: Equatable {
    var r: SIMD4<Float>
    var g: SIMD4<Float>
    var b: SIMD4<Float>
    var range: SIMD4<Float>
    var params: SIMD4<Float> = .zero
}

struct ColourMapping: Equatable, Sendable {
    var matrix: YCbCrMatrix
    var fullRange: Bool
    var layer: LayerColourSpace
    var matrixAssumed = false
    var chromaOffset = ColourMapping.leftSitedChroma

    static let leftSitedChroma = SIMD2<Double>(0.5, 0)

    static let standard = ColourMapping(matrix: .bt709, fullRange: false, layer: .sRGB)

    private static let chromaOffsets: [String: SIMD2<Double>] = [
        kCVImageBufferChromaLocation_Left as String: leftSitedChroma,
        kCVImageBufferChromaLocation_Center as String: SIMD2(0, 0),
        kCVImageBufferChromaLocation_TopLeft as String: SIMD2(0.5, 0.5),
        kCVImageBufferChromaLocation_Top as String: SIMD2(0, 0.5),
        kCVImageBufferChromaLocation_BottomLeft as String: SIMD2(0.5, -0.5),
        kCVImageBufferChromaLocation_Bottom as String: SIMD2(0, -0.5),
    ]

    private static let matrices: [String: YCbCrMatrix] = [
        kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String: .bt601,
        kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String: .bt709,
        kCVImageBufferYCbCrMatrix_ITU_R_2020 as String: .bt2020,
        kCVImageBufferYCbCrMatrix_SMPTE_240M_1995 as String: .bt709,
    ]
    private static let wideGamut: [String: ColourPrimaries] = [
        kCVImageBufferColorPrimaries_ITU_R_2020 as String: .bt2020,
        kCVImageBufferColorPrimaries_P3_D65 as String: .p3,
        kCVImageBufferColorPrimaries_DCI_P3 as String: .p3,
    ]
    static func decide(_ tags: ColourTags, mode: ColourMode) -> ColourMapping {
        var m = ColourMapping.standard
        m.fullRange = tags.fullRange
        if let matrix = tags.matrix.flatMap({ Self.matrices[$0] }) {
            m.matrix = matrix
        } else {
            m.matrixAssumed = true
        }
        let primaries = tags.primaries.flatMap { Self.wideGamut[$0] } ?? .bt709
        let curve: LayerCurve =
            switch mode {
            case .automatic, .sRGB: .sRGB
            case .bt1886: .gamma24
            case .legacy709: .camera709
            }
        m.layer = LayerColourSpace(primaries: primaries, curve: curve)
        m.chromaOffset = tags.chromaLocation.flatMap { Self.chromaOffsets[$0] } ?? Self.leftSitedChroma
        return m
    }

    func constants(tenBit: Bool) -> PresentColourConstants {
        let (kr, kb) = matrix.weights
        let kg = 1 - kr - kb
        let r = SIMD4<Float>(1, 0, Float(2 * (1 - kr)), 0)
        let g = SIMD4<Float>(1, Float(-2 * kb * (1 - kb) / kg), Float(-2 * kr * (1 - kr) / kg), 0)
        let b = SIMD4<Float>(1, Float(2 * (1 - kb)), 0, 0)
        let bits = tenBit ? 10.0 : 8.0
        let toCode = tenBit ? 65535.0 / 64.0 : 255.0
        let step = pow(2, bits - 8)
        let (yOff, yDen, cDen): (Double, Double, Double) =
            fullRange
            ? (0, pow(2, bits) - 1, pow(2, bits) - 1)
            : (16 * step, 219 * step, 224 * step)
        let cOff = 128 * step
        let range = SIMD4<Float>(Float(toCode / yDen), Float(-yOff / yDen), Float(toCode / cDen), Float(-cOff / cDen))
        return PresentColourConstants(r: r, g: g, b: b, range: range)
    }

    var summary: String {
        "\(matrix.rawValue)\(matrixAssumed ? " (assumed)" : ""), \(fullRange ? "full" : "video") range, layer \(layer.summary), chroma offset \(chromaOffset.x),\(chromaOffset.y) px"
    }
}
