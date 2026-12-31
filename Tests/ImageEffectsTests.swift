// swiftc Sources/ImageEffects.swift Tests/ImageEffectsTests.swift -o /tmp/notcha-effects && /tmp/notcha-effects
import CoreImage

@main
struct ImageEffectsTests {
    static func main() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 80)
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0))
            .cropped(to: CGRect(x: 0, y: 0, width: 50, height: 80))
        let context = CIContext()
        let source = context.createCGImage(red.composited(over: CIImage(color: .black)), from: bounds)!
        func pixel(_ image: CGImage, _ y: Int) -> [UInt8] {
            var rgba = [UInt8](repeating: 0, count: 4)
            context.render(CIImage(cgImage: image), toBitmap: &rgba, rowBytes: 4,
                           bounds: CGRect(x: 49, y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            return rgba
        }
        let blurred = ImageEffects(regions: [
            BlurRegion(filter: .box, shape: .rectangle(CGRect(x: 0.3, y: 0, width: 0.4, height: 0.5)))
        ]).render(source)!
        precondition(blurred.width == 100 && blurred.height == 80)
        precondition(pixel(blurred, 60)[0] < 250 && pixel(blurred, 60)[0] > 0)
        precondition(pixel(blurred, 20) == pixel(source, 20))
        let stroke = BlurRegion(filter: .gaussian, shape: .stroke([
            CGPoint(x: 0.2, y: 0.5), CGPoint(x: 0.5, y: 0.25), CGPoint(x: 0.8, y: 0.5)
        ], diameter: 0.1))
        let dot = BlurRegion(filter: .box, shape: .stroke([CGPoint(x: 0.5, y: 0.75)], diameter: 0.1))
        let painted = ImageEffects(regions: [stroke, dot]).render(source)!
        precondition(pixel(painted, 60)[0] < 250)
        precondition(pixel(painted, 40) == pixel(source, 40))
        precondition(pixel(painted, 20) == pixel(blurred, 60))
        precondition(pixel(painted, 10) == pixel(source, 10))
        let gray = pixel(ImageEffects(saturation: 0).render(source)!, 20)
        precondition(gray[0] == gray[1] && gray[1] == gray[2])
        let redPixel = pixel(source, 20)
        precondition(pixel(ImageEffects().render(source)!, 20) == redPixel)
        precondition(pixel(ImageEffects(hue: .pi).render(source)!, 20) != redPixel)
        precondition(pixel(ImageEffects(contrast: 0).render(source)!, 20) != redPixel)
        let noisy = ImageEffects(grain: 1).render(source)!
        precondition((0..<20).contains { pixel(noisy, $0) != redPixel })
        let preview = ImageEffects(hue: 1, contrast: 1.2, grain: 0.5).render(source, maxSide: 50)!
        precondition(preview.width == 50 && preview.height == 40)
    }
}
