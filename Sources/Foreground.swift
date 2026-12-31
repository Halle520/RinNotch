import CoreImage
import ImageIO
import Vision

enum Foreground {
    enum Failure: Error { case noSubject, processing }

    static func upright(_ source: CGImageSource) -> CGImage? {
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        guard let orientation = properties?[kCGImagePropertyOrientation] as? Int32,
              (2...8).contains(orientation) else { return image }
        let rotated = CIImage(cgImage: image).oriented(forExifOrientation: orientation)
        return CIContext().createCGImage(rotated, from: rotated.extent)
    }

    static func extract(_ image: CGImage) throws -> CGImage {
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
            throw Failure.noSubject
        }
        try Task.checkCancellation()
        let mask = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
        try Task.checkCancellation()
        return try apply(mask, to: image)
    }

    static func apply(_ mask: CVPixelBuffer, to image: CGImage) throws -> CGImage {
        guard CVPixelBufferGetWidth(mask) == image.width, CVPixelBufferGetHeight(mask) == image.height else {
            throw Failure.processing
        }
        // Treat coverage as linear data. Match Core Graphics bitmap row order (top first).
        let matte = CIImage(cvPixelBuffer: mask, options: [.colorSpace: NSNull()])
        var coverage = [UInt8](repeating: 0, count: image.width * image.height)
        CIContext().render(matte, toBitmap: &coverage, rowBytes: image.width,
                           bounds: matte.extent, format: .R8, colorSpace: nil)
        return try refine(image, coverage: coverage)
    }

    static func refine(_ image: CGImage, coverage: [UInt8]) throws -> CGImage {
        let w = image.width, h = image.height
        guard coverage.count == w * h,
              let bitmap = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                     bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = bitmap.data else { throw Failure.processing }
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = data.assumingMemoryBound(to: SIMD4<UInt8>.self)
        var visible = false
        // Sample only fully classified pixels, which stay unchanged until the second pass.
        // Fit mixed edge colors to local foreground/background pairs. Reject unrelated
        // textures and low contrast pairs so wispy, low-coverage details keep their matte.
        for y in 0..<h {
            try Task.checkCancellation()
            for x in 0..<w {
                let i = y*w+x
                let a = coverage[i]
                guard a > 0, a < 255 else { continue }
                let original = pixels[i]
                let alpha = Float(a) / 255
                pixels[i] = SIMD4<UInt8>((SIMD4<Float>(original) * alpha).rounded(.toNearestOrAwayFromZero))
                guard original.w == 255 else { continue }
                var fg: Int?, bg: Int?
                for r in 1...6 {
                    for dy in [-r, 0, r] where y+dy >= 0 && y+dy < h {
                        for dx in [-r, 0, r] where x+dx >= 0 && x+dx < w {
                            let j = i+dy*w+dx
                            guard pixels[j].w == 255 else { continue }
                            if coverage[j] == 255 && fg == nil { fg = j }
                            if coverage[j] == 0 && bg == nil { bg = j }
                        }
                    }
                    if fg != nil && bg != nil { break }
                }
                guard let fg, let bg else { continue }
                let background = SIMD4<Float>(pixels[bg])
                let span = SIMD4<Float>(pixels[fg]) - background
                let contrast = (span * span).sum()
                guard contrast > 1600 else { continue }
                let offset = SIMD4<Float>(original) - background
                let estimate = min(1, max(0, (offset * span).sum() / contrast))
                let residual = offset - span * estimate
                let confidence = max(0, 1 - (residual * residual).sum() / 900)
                guard confidence > 0, abs(estimate - alpha) < 0.35 else { continue }
                let refined = alpha + (estimate - alpha) * confidence * 0.65
                let clean = SIMD4<Float>(original) + span * ((1 - estimate) * confidence)
                let bounded = clean.clamped(lowerBound: .zero, upperBound: .init(repeating: 255))
                pixels[i] = SIMD4<UInt8>((bounded * refined).rounded(.toNearestOrAwayFromZero))
            }
        }
        for i in coverage.indices {
            if coverage[i] == 0 { pixels[i] = .zero }
            visible = visible || pixels[i].w != 0
        }
        guard visible else { throw Failure.noSubject }
        guard let result = bitmap.makeImage() else { throw Failure.processing }
        return result
    }
}
