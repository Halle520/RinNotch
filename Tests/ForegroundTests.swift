// swiftc -O Sources/Foreground.swift Sources/ImageEffects.swift Tests/ForegroundTests.swift -o /tmp/foreground
// Optional arguments are paths to public test images with visible subjects.
import AppKit

@main
struct ForegroundTests {
    static func bitmap(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    static func pixels(_ image: CGImage, over gray: CGFloat? = nil) -> [SIMD4<UInt8>] {
        let ctx = bitmap(image.width, image.height)
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        if let gray {
            ctx.setFillColor(gray: gray, alpha: 1)
            ctx.fill(bounds)
        }
        ctx.draw(image, in: bounds)
        return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: SIMD4<UInt8>.self),
                                         count: image.width * image.height))
    }

    static func main() throws {
        // One-pixel black strand and a soft edge photographed against white.
        let ctx = bitmap(9, 2)
        let row: [UInt8] = [255, 223, 0, 127, 255, 255, 255, 255, 255]
        let data = ctx.data!.assumingMemoryBound(to: SIMD4<UInt8>.self)
        for i in row.indices { data[i] = .init(row[i], row[i], row[i], 255) }
        data[6] = .init(100, 0, 0, 128)
        data[7] = data[6]
        let input = ctx.makeImage()!
        let mask: [UInt8] = [0, 32, 255, 128, 0, 0, 128, 255, 0] + Array(repeating: 255, count: 9)
        // A padded, asymmetric buffer catches vertical flips and row-stride errors.
        var buffer: CVPixelBuffer?
        precondition(CVPixelBufferCreate(nil, 9, 2, kCVPixelFormatType_OneComponent8, nil, &buffer) == kCVReturnSuccess)
        let matte = buffer!
        CVPixelBufferLockBaseAddress(matte, [])
        let address = CVPixelBufferGetBaseAddress(matte)!.assumingMemoryBound(to: UInt8.self)
        for i in mask.indices { address[i / 9 * CVPixelBufferGetBytesPerRow(matte) + i % 9] = mask[i] }
        CVPixelBufferUnlockBaseAddress(matte, [])
        let result = try Foreground.apply(matte, to: input)
        let rgba = pixels(result)
        precondition(rgba.map(\.w) == [0, 32, 255, 128, 0, 0, 64, 128, 0] + Array(repeating: 0, count: 9))
        precondition(rgba[6].x == 50)
        for gray: CGFloat in [0, 1] {
            let composite = pixels(result, over: gray)
            for i in 0...4 {
                let expected = gray == 0 ? 0 : Int(row[i])
                precondition(abs(Int(composite[i].x) - expected) <= 1)
            }
        }
        for filter in BlurFilter.allCases {
            let region = BlurRegion(filter: filter, shape: .rectangle(CGRect(x: 0, y: 0, width: 1, height: 1)))
            let effects = ImageEffects(saturation: 0.5, hue: 1, contrast: 1.1, grain: 0.4, regions: [region])
            let output = effects.render(result)!
            precondition(pixels(output).map(\.w) == rgba.map(\.w))
        }
        do {
            _ = try Foreground.refine(input, coverage: Array(repeating: 0, count: 18))
            preconditionFailure("Accepted empty mask")
        } catch Foreground.Failure.noSubject {}
        let encoded = NSMutableData()
        let destination = CGImageDestinationCreateWithData(encoded, "public.tiff" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, result, [kCGImagePropertyOrientation: 6] as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        let rotated = Foreground.upright(CGImageSourceCreateWithData(encoded, nil)!)!
        precondition(rotated.width == 2 && rotated.height == 9)
        precondition(pixels(rotated)[5].w == 255 && pixels(rotated)[4].w == 0)
        print("Edge, alpha, filters, empty mask and orientation passed")
        for path in CommandLine.arguments.dropFirst() {
            let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)!
            let image = Foreground.upright(source)!
            let cutout = try Foreground.extract(image)
            precondition(cutout.width == image.width && cutout.height == image.height)
            let png = NSBitmapImageRep(cgImage: cutout).representation(using: .png, properties: [:])!
            let decoded = Foreground.upright(CGImageSourceCreateWithData(png as CFData, nil)!)!
            let alpha = pixels(decoded).map(\.w)
            precondition(alpha == pixels(cutout).map(\.w))
            let soft = alpha.filter { $0 > 0 && $0 < 255 }.count
            precondition(alpha.contains(0) && alpha.contains(255) && soft > 0)
            print("Vision and PNG passed", image.width, image.height, "partial pixels", soft)
        }
    }
}
