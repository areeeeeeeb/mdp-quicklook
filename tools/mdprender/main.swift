// mdprender: exercise Shared/MDPDocument.swift outside Quick Look.
// Build: swiftc -O Shared/MDPDocument.swift tools/mdprender/main.swift -o build/mdprender
// Usage: mdprender <file.mdp> <out-dir> [maxPixelSize]
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

func writePNG(_ img: CGImage, _ url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: mdprender <file.mdp> <out-dir> [maxPixelSize]"); exit(2) }
let out = URL(fileURLWithPath: args[2], isDirectory: true)
let maxPx = args.count > 3 ? Int(args[3]) : nil
do {
    let t0 = Date()
    let doc = try MDPDocument(url: URL(fileURLWithPath: args[1]))
    print("canvas \(doc.width)x\(doc.height) thumb \(doc.thumbWidth)x\(doc.thumbHeight) layers \(doc.layers.count)")
    for l in doc.layers { print("  \(l.id) '\(l.name)' mode=\(l.mode) alpha=\(l.alpha) visible=\(l.visible) clip=\(l.clipping) binType=\(l.binType)") }
    writePNG(try doc.thumbnail(), out.appendingPathComponent("thumb.png"))
    let t1 = Date()
    let c = try doc.composite(maxPixelSize: maxPx)
    print(String(format: "composite %dx%d in %.0f ms (total %.0f ms)", c.width, c.height,
                 Date().timeIntervalSince(t1) * 1000, Date().timeIntervalSince(t0) * 1000))
    writePNG(c, out.appendingPathComponent("composite.png"))
} catch {
    print("error: \(error)"); exit(1)
}
