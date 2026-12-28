// mdprender: exercise Shared/MDPDocument.swift outside Quick Look.
// Build: make render
// Usage: mdprender <file.mdp> <out-dir> [maxPixelSize]   render thumb.png + composite.png
//        mdprender --compare <file.mdp>...               compare each composite to its embedded thumbnail
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Accelerate

func writePNG(_ img: CGImage, _ url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}

/// Draws an image over white into a w×h RGBA buffer, downscaling with vImage (proper area filtering).
func flatten(_ img: CGImage, _ w: Int, _ h: Int) -> [UInt8] {
    // Flatten over white at the image's own size first.
    let (sw, sh) = (img.width, img.height)
    var src = [UInt8](repeating: 0, count: sw * sh * 4)
    let ctx = CGContext(data: &src, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: sw * 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: sw, height: sh))
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: sw, height: sh))
    if (sw, sh) == (w, h) { return src }
    var dst = [UInt8](repeating: 0, count: w * h * 4)
    src.withUnsafeMutableBytes { s in
        dst.withUnsafeMutableBytes { d in
            var sb = vImage_Buffer(data: s.baseAddress, height: vImagePixelCount(sh), width: vImagePixelCount(sw), rowBytes: sw * 4)
            var db = vImage_Buffer(data: d.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            _ = vImageScale_ARGB8888(&sb, &db, nil, vImage_Flags(kvImageHighQualityResampling))
        }
    }
    return dst
}

/// Mean absolute difference per color channel (0–255) between the composite and the embedded thumbnail.
func compare(_ path: String) throws -> Double {
    let doc = try MDPDocument(url: URL(fileURLWithPath: path))
    let (w, h) = (doc.thumbWidth, doc.thumbHeight)
    let a = flatten(try doc.thumbnail(), w, h)
    let b = flatten(try doc.composite(maxPixelSize: 2048), w, h)
    var sum = 0
    for i in stride(from: 0, to: a.count, by: 4) { for c in 0 ..< 3 { sum += abs(Int(a[i + c]) - Int(b[i + c])) } }
    return Double(sum) / Double(w * h * 3)
}

let args = Array(CommandLine.arguments.dropFirst())
if args.first == "--compare" {
    for path in args.dropFirst() {
        let name = (path as NSString).lastPathComponent
        do { print(String(format: "%6.2f  %@", try compare(path), name)) }
        catch { print("  FAIL  \(name): \(error)") }
    }
    exit(0)
}

guard args.count >= 2 else {
    print("usage: mdprender <file.mdp> <out-dir> [maxPixelSize]\n       mdprender --compare <file.mdp>...")
    exit(2)
}
let out = URL(fileURLWithPath: args[1], isDirectory: true)
do {
    let t0 = Date()
    let doc = try MDPDocument(url: URL(fileURLWithPath: args[0]))
    print("canvas \(doc.width)x\(doc.height) thumb \(doc.thumbWidth)x\(doc.thumbHeight) layers \(doc.layers.count)")
    for l in doc.layers {
        print("  \(l.id) '\(l.name)' \(l.isFolder ? "folder " : "")mode=\(l.mode) alpha=\(l.alpha) visible=\(l.visible) clip=\(l.clipping)")
    }
    writePNG(try doc.thumbnail(), out.appendingPathComponent("thumb.png"))
    let t1 = Date()
    let c = try doc.composite(maxPixelSize: args.count > 2 ? Int(args[2]) : nil)
    print(String(format: "composite %dx%d in %.0f ms (total %.0f ms)", c.width, c.height,
                 Date().timeIntervalSince(t1) * 1000, Date().timeIntervalSince(t0) * 1000))
    writePNG(c, out.appendingPathComponent("composite.png"))
} catch {
    print("error: \(error)"); exit(1)
}
