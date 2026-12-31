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
        let blurred = ImageEffects(regions: [CGRect(x: 0.3, y: 0, width: 0.4, height: 0.5)]).render(source)!
        precondition(blurred.width == 100 && blurred.height == 80)
        precondition(pixel(blurred, 60)[0] < 250 && pixel(blurred, 60)[0] > 0)
        precondition(pixel(blurred, 20) == pixel(source, 20))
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
