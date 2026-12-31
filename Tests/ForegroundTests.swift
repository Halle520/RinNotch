// swiftc -O Sources/Foreground.swift Sources/ImageEffects.swift Sources/EditorState.swift Tests/ForegroundTests.swift -o /tmp/foreground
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

    static func corrections() throws {
        let ctx = bitmap(80, 40)
        let data = ctx.data!.assumingMemoryBound(to: SIMD4<UInt8>.self)
        for i in 0..<3200 { data[i] = .init(UInt8(i % 80), UInt8(i / 80), 80, 255) }
        data[425] = .init(22, 51, 0, 128)
        data[426] = .zero
        let original = ctx.makeImage()!
        let automatic = try Foreground.refine(original, coverage: (0..<3200).map { $0 >= 1600 ? 255 : 0 })
        let source = pixels(original), auto = pixels(automatic)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CutoutStroke.point(CGPoint(x: x / 4, y: y / 4), canvas: CGSize(width: 20, height: 10),
                               image: CGSize(width: 80, height: 40))
        }
        let keep = CutoutStroke(mode: .keep, diameter: 5, points: [point(5.5, 5.5), point(60.5, 5.5)])
        let erase = CutoutStroke(mode: .erase, diameter: 3, points: [point(25.5, 5.5)])
        var history = EditHistory([CutoutStroke]())
        func render(_ side: CGFloat? = nil) -> CGImage {
            CutoutStroke.composite(original: original, automatic: automatic,
                                   strokes: history.current, maxSide: side)!
        }
        history.edit { $0.append(keep) }
        let restored = pixels(render())
        for i in restored.indices {
            let x = i % 80, y = i / 80
            let dx = x - min(60, max(5, x)), dy = y - 5
            precondition(restored[i] == (dx*dx + dy*dy <= 6 ? source[i] : auto[i]), "Selection at \(x),\(y)")
        }
        let small = pixels(render(40))
        precondition(small[2*40+10].w == 255 && small[7*40+10].w == 0)
        history.edit { $0.append(erase) }
        let erased = pixels(render())
        precondition(erased[425] == .zero && erased[421] == source[421])
        history.undo()
        precondition(pixels(render()) == restored)
        history.undo()
        precondition(pixels(render()) == auto)
        history.redo()
        history.redo()
        precondition(pixels(render()) == erased)
        history.edit { $0.append(keep) }
        precondition(pixels(render()) == restored)
        history.edit { $0.removeAll() }
        precondition(pixels(render()) == auto)
        history.undo()
        let output = ImageEffects().render(render())!
        let png = NSBitmapImageRep(cgImage: output).representation(using: .png, properties: [:])!
        let tiff = NSBitmapImageRep(data: png)!.tiffRepresentation(using: .lzw, factor: 0)!
        for bytes in [png, tiff] {
            let decoded = Foreground.upright(CGImageSourceCreateWithData(bytes as CFData, nil)!)!
            precondition(decoded.width == 80 && decoded.height == 40)
            let result = pixels(decoded)
            precondition(result.map(\.w) == restored.map(\.w))
            precondition(result[421] == source[421])
        }
        // A stroke leaving the canvas must not smear along the edge. Repaint
        // just one pixel of the erased automatic foreground on a zoomed canvas.
        let edge = CutoutStroke(mode: .erase, diameter: 3,
                                points: [point(0.5, 30.5), point(-5, 30.5), point(-5, 39.5)])
        let tap = CutoutStroke.point(CGPoint(x: 1.25, y: 76.25), canvas: CGSize(width: 200, height: 100),
                                    image: CGSize(width: 80, height: 40))
        history.edit { $0.append(edge) }
        let clipped = pixels(render())
        precondition(clipped[2400] == .zero && clipped[2401] == .zero && clipped[3120] == source[3120])
        history.edit { $0.append(CutoutStroke(mode: .keep, diameter: 1, points: [tap])) }
        let precise = pixels(render())
        precondition(precise[2400] == source[2400] && precise[2401] == .zero)
        print("Scaled Keep, Erase, original RGBA, stroke history, reset, PNG and TIFF passed")
    }

    static func main() throws {
        try corrections()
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
        let labels = try Foreground.Labels(matte)
        for scale: CGFloat in [0.31, 1, 43.75] {
            let size = CGSize(width: 9 * scale, height: 2 * scale)
            func hit(_ x: CGFloat, _ y: CGFloat) -> Int? {
                labels.subject(at: CGPoint(x: x * scale, y: y * scale), in: size)
            }
            precondition(hit(0, 0) == nil && hit(-1, 0) == nil && hit(9, 1) == nil && hit(1, 2) == nil)
            precondition(hit(1.5, 0.5) == 32 && hit(1.5, 1.5) == 255 && hit(3.5, 0.5) == 128)
        }
        let highlights = pixels(labels.highlight([32, 128])!)
        precondition(highlights[0].w == 0 && highlights[1].y > highlights[1].x)
        precondition(highlights[10].x > highlights[10].y)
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
            let detection = try Foreground.detect(image)
            let ids = detection.instances
            print("Instances", ids.count)
            do {
                _ = try detection.extract([])
                preconditionFailure("Accepted empty selection")
            } catch Foreground.Failure.noSubject {}
            let cutout = try detection.extract(ids)
            if ids.count > 1 {
                let size = CGSize(width: CGFloat(image.width) * 0.37, height: CGFloat(image.height) * 0.37)
                let combined = pixels(cutout)
                for id in ids.prefix(2) {
                    let single = pixels(try detection.extract([id]))
                    var kept = 0, excluded = 0
                    for y in stride(from: 0, to: image.height, by: 8) {
                        for x in stride(from: 0, to: image.width, by: 8) {
                            let i = y * image.width + x
                            guard combined[i].w == 255 else { continue }
                            let point = CGPoint(x: CGFloat(x) * 0.37, y: CGFloat(y) * 0.37)
                            guard let label = detection.labels.subject(at: point, in: size) else { continue }
                            if label == id && single[i].w == 255 { kept += 1 }
                            if label != id && single[i].w == 0 { excluded += 1 }
                        }
                    }
                    precondition(kept > 0 && excluded > 0)
                }
                print("Individual and combined selections passed")
            }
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
