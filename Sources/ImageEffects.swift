import CoreImage

enum BlurFilter: String, CaseIterable {
    case box = "CIBoxBlur", gaussian = "CIGaussianBlur"
}

struct BlurRegion: Equatable {
    enum Shape: Equatable {
        case rectangle(CGRect)
        case stroke([CGPoint], diameter: CGFloat)
    }
    let filter: BlurFilter
    let shape: Shape

    // Points use a top-left origin. Diameter is a fraction of the longer side.
    func paint(in mask: CGContext, bounds: CGRect) {
        func point(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x * bounds.width, y: (1 - p.y) * bounds.height)
        }
        switch shape {
        case .rectangle(let r):
            mask.fill(CGRect(x: r.minX * bounds.width, y: (1 - r.maxY) * bounds.height,
                             width: r.width * bounds.width, height: r.height * bounds.height).integral)
        case .stroke(let points, let diameter):
            guard let first = points.first else { return }
            let width = diameter * max(bounds.width, bounds.height)
            let center = point(first)
            mask.fillEllipse(in: CGRect(origin: center, size: .zero).insetBy(dx: -width / 2, dy: -width / 2))
            mask.setLineWidth(width)
            mask.setLineCap(.round)
            mask.setLineJoin(.round)
            mask.addLines(between: points.map(point))
            mask.strokePath()
        }
    }
}

struct ImageEffects: Equatable {
    var saturation = 1.0
    var hue = 0.0
    var contrast = 1.0
    var grain = 0.0
    var regions: [BlurRegion] = []

    private static let context = CIContext(options: [.cacheIntermediates: false])

    func render(_ source: CGImage, maxSide: CGFloat? = nil) -> CGImage? {
        let side = CGFloat(max(source.width, source.height))
        let scale = min(1, (maxSide ?? side) / side)
        var image = CIImage(cgImage: source)
        if scale < 1 {
            image = image.transformed(by: .init(scaleX: scale, y: scale))
        }
        let bounds = image.extent.integral
        if saturation != 1 || contrast != 1 {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: saturation, kCIInputContrastKey: contrast
            ])
        }
        if hue != 0 {
            image = image.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: hue])
        }
        if grain > 0, let noise = CIFilter(name: "CIRandomGenerator")?.outputImage {
            let gray = noise.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: grain * 0.35)
                ])
            image = gray.applyingFilter("CISourceAtopCompositing", parameters: [kCIInputBackgroundImageKey: image])
        }
        let base = image
        for filter in BlurFilter.allCases {
            let selections = regions.filter { $0.filter == filter }
            guard !selections.isEmpty else { continue }
            guard let mask = CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
                                       bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                       bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            mask.setFillColor(gray: 0, alpha: 1)
            mask.fill(bounds)
            mask.setFillColor(gray: 1, alpha: 1)
            mask.setStrokeColor(gray: 1, alpha: 1)
            for selection in selections { selection.paint(in: mask, bounds: bounds) }
            guard let bitmap = mask.makeImage() else { return nil }
            let blurred = base.clampedToExtent().applyingFilter(filter.rawValue, parameters: [
                kCIInputRadiusKey: max(8, side * 0.012) * scale
            ])
            // Blur color only. Restore source coverage so a cutout cannot bleed into clear pixels.
            let covered = blurred.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)
            ]).applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: base])
            image = covered.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: CIImage(cgImage: bitmap)
            ]).cropped(to: bounds)
        }
        return Self.context.createCGImage(image, from: bounds)
    }
}
