import CoreImage

struct ImageEffects: Equatable {
    var saturation = 1.0
    var hue = 0.0
    var contrast = 1.0
    var grain = 0.0
    // Normalized rectangles measured from the top left of the image.
    var regions: [CGRect] = []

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
        if !regions.isEmpty {
            let blurred = image.clampedToExtent().applyingFilter("CIBoxBlur", parameters: [
                kCIInputRadiusKey: max(8, side * scale * 0.012)
            ])
            var mask = CIImage(color: .black).cropped(to: bounds)
            for r in regions {
                let rect = CGRect(x: r.minX * bounds.width, y: (1 - r.maxY) * bounds.height,
                                  width: r.width * bounds.width, height: r.height * bounds.height)
                    .integral.intersection(bounds)
                if !rect.isEmpty {
                    mask = CIImage(color: .white).cropped(to: rect).composited(over: mask)
                }
            }
            image = blurred.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask
            ])
        }
        return Self.context.createCGImage(image, from: bounds)
    }
}
