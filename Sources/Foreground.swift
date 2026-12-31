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

    // Vision labels and SwiftUI tap locations both start at the top left.
    struct Labels {
        let width: Int
        let height: Int
        private let ids: [UInt8]

        init(_ buffer: CVPixelBuffer) throws {
            guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8,
                  CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
                throw Failure.processing
            }
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw Failure.processing }
            width = CVPixelBufferGetWidth(buffer)
            height = CVPixelBufferGetHeight(buffer)
            var values = [UInt8]()
            values.reserveCapacity(width * height)
            for row in 0..<height {
                let start = base.advanced(by: row * CVPixelBufferGetBytesPerRow(buffer))
                values.append(contentsOf: UnsafeBufferPointer(start: start.assumingMemoryBound(to: UInt8.self), count: width))
            }
            ids = values
        }

        func subject(at point: CGPoint, in size: CGSize) -> Int? {
            guard point.x >= 0, point.y >= 0, point.x < size.width, point.y < size.height else { return nil }
            let x = min(width - 1, Int(point.x / size.width * CGFloat(width)))
            let y = min(height - 1, Int(point.y / size.height * CGFloat(height)))
            let id = ids[y * width + x]
            return id == 0 ? nil : Int(id)
        }

        func highlight(_ selection: IndexSet) -> CGImage? {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let pixels = context.data?.assumingMemoryBound(to: SIMD4<UInt8>.self) else { return nil }
            for i in ids.indices where ids[i] != 0 {
                let id = ids[i]
                let edge = i < width || i >= ids.count - width || i % width == 0 || i % width == width - 1
                    || ids[i-1] != id || ids[i+1] != id || ids[i-width] != id || ids[i+width] != id
                if selection.contains(Int(id)) {
                    pixels[i] = edge ? .init(0, 255, 210, 255) : .init(0, 110, 90, 115)
                } else {
                    pixels[i] = edge ? .init(255, 195, 55, 255) : .init(64, 45, 8, 64)
                }
            }
            return context.makeImage()
        }
    }

    struct Detection {
        let image: CGImage
        let handler: VNImageRequestHandler
        let observation: VNInstanceMaskObservation
        let labels: Labels
        var instances: IndexSet { observation.allInstances }

        func extract(_ selection: IndexSet) throws -> CGImage {
            guard !selection.isEmpty, selection.isSubset(of: instances) else { throw Failure.noSubject }
            try Task.checkCancellation()
            let mask = try observation.generateScaledMaskForImage(forInstances: selection, from: handler)
            try Task.checkCancellation()
            return try Foreground.apply(mask, to: image)
        }
    }

    static func detect(_ image: CGImage) throws -> Detection {
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
            throw Failure.noSubject
        }
        try Task.checkCancellation()
        return Detection(image: image, handler: handler, observation: observation,
                         labels: try Labels(observation.instanceMask))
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

// Store paths in image coordinates relative to the top left, independent of the
// preview resolution. Only the current render needs a bitmap, even after undo.
struct CutoutStroke: Equatable {
    enum Mode { case keep, erase }
    let mode: Mode
    let diameter: CGFloat // original pixels
    var points: [CGPoint]

    static func point(_ location: CGPoint, canvas: CGSize, image: CGSize) -> CGPoint {
        CGPoint(x: location.x / canvas.width * image.width,
                y: location.y / canvas.height * image.height)
    }

    static func composite(original: CGImage, automatic: CGImage, strokes: [Self],
                          maxSide: CGFloat? = nil) -> CGImage? {
        guard original.width == automatic.width, original.height == automatic.height else { return nil }
        guard !strokes.isEmpty else { return automatic }
        let bounds = CGRect(x: 0, y: 0, width: original.width, height: original.height)
        let side = max(bounds.width, bounds.height)
        let scale = min(1, (maxSide ?? side) / side)
        let w = max(1, Int((bounds.width * scale).rounded()))
        let h = max(1, Int((bounds.height * scale).rounded()))
        func bitmap(_ image: CGImage) -> CGContext? {
            guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return context
        }
        guard let source = bitmap(original), let result = bitmap(automatic),
              let input = source.data?.assumingMemoryBound(to: UInt32.self),
              let output = result.data?.assumingMemoryBound(to: UInt32.self) else { return nil }
        defer { withExtendedLifetime(source) {} }

        // Bitmap rows already start at the top. Test pixel centers against each
        // round-ended segment in original coordinates, including single clicks.
        let sx = CGFloat(w) / bounds.width, sy = CGFloat(h) / bounds.height
        for stroke in strokes {
            guard var a = stroke.points.first else { continue }
            let radius = stroke.diameter / 2
            for b in stroke.points {
                if Task.isCancelled { return nil }
                let left = max(0, Int(floor((min(a.x, b.x) - radius) * sx)))
                let right = min(w, Int(ceil((max(a.x, b.x) + radius) * sx)))
                let top = max(0, Int(floor((min(a.y, b.y) - radius) * sy)))
                let bottom = min(h, Int(ceil((max(a.y, b.y) + radius) * sy)))
                defer { a = b }
                guard left < right, top < bottom else { continue }
                let dx = b.x - a.x, dy = b.y - a.y
                let lengthSquared = dx*dx + dy*dy
                for y in top..<bottom {
                    let py = (CGFloat(y) + 0.5) / sy - a.y
                    for x in left..<right {
                        let px = (CGFloat(x) + 0.5) / sx - a.x
                        let t = lengthSquared == 0 ? 0 : min(1, max(0, (px*dx + py*dy) / lengthSquared))
                        let u = px - t*dx, v = py - t*dy
                        if u*u + v*v <= radius*radius {
                            let i = y*w + x
                            output[i] = stroke.mode == .keep ? input[i] : 0
                        }
                    }
                }
            }
        }
        return result.makeImage()
    }
}
