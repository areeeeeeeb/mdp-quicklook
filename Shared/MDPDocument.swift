// MDPDocument.swift
// Parser + renderer for FireAlpaca / MediBang Paint `.mdp` files. Format: docs/MDP_FORMAT.md
// Compiled into both Quick Look extensions.

import Foundation
import CoreGraphics
import Compression

struct MDPError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct MDPLayer {
    var id, parentId: Int
    var name, mode: String
    var alpha: Int
    var visible, clipping, masking: Bool
    var ofsx, ofsy, width, height: Int
    var binType: Int
    var bin: String?
    var isFolder: Bool   // type="folder": has a `bin` name but no pixel chunk
    var isRotatedText: Bool
}

final class MDPDocument {
    let width, height: Int
    let checkerBG: Bool
    let bgColor: (r: Int, g: Int, b: Int)
    let thumbWidth, thumbHeight: Int
    let layers: [MDPLayer]   // bottom → top

    /// Larger canvases/layers are refused (callers fall back to the embedded thumbnail).
    static let maxPixels = 80_000_000

    private let data: Data
    private var chunks: [String: (compression: UInt32, range: Range<Int>, rawLength: Int)] = [:]
    private let thumbBin: String

    convenience init(url: URL) throws {
        try self.init(data: Data(contentsOf: url, options: .mappedIfSafe))
    }

    init(data: Data) throws {
        self.data = data.startIndex == 0 ? data : Data(data)
        guard data.count >= 20, data.prefix(8) == Data("mdipack\0".utf8) else { throw MDPError("not an .mdp file") }
        let xmlEnd = 20 + Int(self.data.u32(12))
        guard xmlEnd <= data.count else { throw MDPError("truncated header") }

        let xml = try XMLHeader(self.data.subdata(in: 20 ..< xmlEnd))
        width = xml.canvas.int("width")
        height = xml.canvas.int("height")
        guard width > 0, height > 0 else { throw MDPError("bad canvas size") }
        checkerBG = xml.canvas.bool("checkerBG")
        bgColor = (xml.canvas.int("bgColorR", 255), xml.canvas.int("bgColorG", 255), xml.canvas.int("bgColorB", 255))
        thumbWidth = xml.thumb.int("width")
        thumbHeight = xml.thumb.int("height")
        thumbBin = xml.thumb["bin"] ?? "thumb"
        layers = xml.layers.map { a in
            // Text layers store pre-rendered pixels for the text box, positioned by tofsx/tofsy.
            let isText = a["type"] == "text"
            return MDPLayer(id: a.int("id", -1), parentId: a.int("parentId", -1), name: a["name"] ?? "",
                     mode: a["mode"] ?? "normal", alpha: a.int("alpha", 255),
                     visible: a.bool("visible", true), clipping: a.bool("clipping"), masking: a.bool("masking"),
                     ofsx: isText ? a.int("tofsx") : a.int("ofsx"), ofsy: isText ? a.int("tofsy") : a.int("ofsy"),
                     width: a.int("width"), height: a.int("height"),
                     binType: a.int("binType", -1), bin: a["bin"], isFolder: a["type"] == "folder",
                     isRotatedText: isText && (Double(a["rotRad"] ?? "0") ?? 0) != 0)
        }

        // PAC chunks run from the end of the XML to EOF.
        var off = xmlEnd
        while off + 132 <= data.count, self.data.subdata(in: off ..< off + 4) == Data("PAC ".utf8) {
            let total = Int(self.data.u32(off + 4)), dataLength = Int(self.data.u32(off + 12))
            guard total >= dataLength, off + total <= data.count else { throw MDPError("truncated chunk") }
            let name = String(decoding: self.data.subdata(in: off + 68 ..< off + 132).prefix { $0 != 0 }, as: UTF8.self)
            chunks[name] = (self.data.u32(off + 8), off + total - dataLength ..< off + total, Int(self.data.u32(off + 16)))
            off += total
        }
    }

    // MARK: - Public rendering

    /// The flattened thumbnail the app embeds (≤ 256 px on its long side).
    func thumbnail() throws -> CGImage {
        guard thumbWidth > 0, thumbHeight > 0 else { throw MDPError("no thumbnail") }
        let bytes = try chunkPayload(thumbBin)
        guard bytes.count >= thumbWidth * thumbHeight * 4 else { throw MDPError("short thumbnail") }
        return try Raster(x: 0, y: 0, width: thumbWidth, height: thumbHeight,
                          bytes: NSMutableData(data: bytes.prefix(thumbWidth * thumbHeight * 4))).image()
    }

    /// Composites all visible layers, scaled so the long side is ≤ `maxPixelSize`.
    /// Throws for anything it can't render faithfully.
    func composite(maxPixelSize: Int? = nil) throws -> CGImage {
        guard width * height <= Self.maxPixels else { throw MDPError("canvas too large") }
        let scale = maxPixelSize.map { min(1, Double($0) / Double(max(width, height))) } ?? 1
        let renderer = Renderer(doc: self, outW: max(1, Int((Double(width) * scale).rounded())),
                                outH: max(1, Int((Double(height) * scale).rounded())))
        let ctx = try renderer.makeContext()
        if !checkerBG { // checkerBG="true" means a transparent background
            ctx.setFillColor(red: CGFloat(bgColor.r) / 255, green: CGFloat(bgColor.g) / 255, blue: CGFloat(bgColor.b) / 255, alpha: 1)
            ctx.fill(renderer.canvasRect)
        }
        try renderer.render(renderer.children(of: -1), into: ctx)
        guard let out = ctx.makeImage() else { throw MDPError("could not create image") }
        return out
    }

    /// The embedded thumbnail when it's big enough, else a full composite; thumbnail on any failure.
    func bestImage(maxPixelSize: Int) -> CGImage? {
        if maxPixelSize <= max(thumbWidth, thumbHeight), let t = try? thumbnail() { return t }
        return (try? composite(maxPixelSize: maxPixelSize)) ?? (try? thumbnail())
    }

    // MARK: - Internals

    /// Draws the layer tree. Layers are listed bottom → top, with each folder listed after its children.
    private struct Renderer {
        let doc: MDPDocument
        let outW, outH: Int
        var canvasRect: CGRect { CGRect(x: 0, y: 0, width: doc.width, height: doc.height) }

        /// Direct children of a folder, bottom → top. Layers whose parent is missing count as top-level.
        func children(of parent: Int) -> [MDPLayer] {
            let ids = Set(doc.layers.map(\.id))
            return doc.layers.filter { $0.parentId == parent || (parent == -1 && !ids.contains($0.parentId)) }
        }

        /// A transparent output-sized bitmap whose user space is canvas pixels with a bottom-left origin.
        func makeContext() throws -> CGContext {
            guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { throw MDPError("could not create bitmap") }
            ctx.interpolationQuality = .high
            ctx.scaleBy(x: CGFloat(outW) / CGFloat(doc.width), y: CGFloat(outH) / CGFloat(doc.height))
            return ctx
        }

        /// Renders sibling layers in order. A clipping layer clips to the nearest non-clipping sibling
        /// below it, whether that's a pixel layer or a folder.
        func render(_ nodes: [MDPLayer], into ctx: CGContext, opacity: CGFloat = 1, depth: Int = 0) throws {
            guard depth < 64 else { throw MDPError("folders nested too deeply") }
            var i = 0
            while i < nodes.count {
                let base = nodes[i]
                var clips: [MDPLayer] = []
                i += 1
                while i < nodes.count, nodes[i].clipping {
                    if nodes[i].visible { clips.append(nodes[i]) }
                    i += 1
                }
                // A hidden base hides its clipping layers too.
                guard base.visible, !base.clipping else { continue }
                let alpha = opacity * CGFloat(base.alpha) / 255

                if clips.isEmpty, base.isFolder, base.mode == "through" {
                    // Pass-through folder: children blend straight into what's below.
                    try render(children(of: base.id), into: ctx, opacity: alpha, depth: depth + 1)
                } else if clips.isEmpty {
                    try draw(base, into: ctx, alpha: alpha, mode: try MDPDocument.blendMode(base.mode), depth: depth)
                } else {
                    // Clip group: draw the base on its own, then each clipping layer masked by the base's alpha.
                    let group = try makeContext()
                    try draw(base, into: group, alpha: 1, mode: .normal, depth: depth)
                    let mask = try alphaMask(of: group)
                    for clip in clips {
                        group.saveGState()
                        group.clip(to: canvasRect, mask: mask)
                        try draw(clip, into: group, alpha: CGFloat(clip.alpha) / 255,
                                 mode: try MDPDocument.blendMode(clip.mode), depth: depth)
                        group.restoreGState()
                    }
                    try drawImage(of: group, into: ctx, alpha: alpha, mode: try MDPDocument.blendMode(base.mode))
                }
            }
        }

        /// Draws one pixel layer, or one folder as an isolated group, with the given opacity and blend mode.
        private func draw(_ node: MDPLayer, into ctx: CGContext, alpha: CGFloat, mode: CGBlendMode, depth: Int) throws {
            if node.isFolder {
                let group = try makeContext()
                try render(children(of: node.id), into: group, depth: depth + 1)
                try drawImage(of: group, into: ctx, alpha: alpha, mode: mode)
            } else if let raster = try doc.decodeLayer(node) { // nil = empty layer
                ctx.saveGState()
                ctx.setAlpha(alpha)
                ctx.setBlendMode(mode)
                ctx.draw(try raster.image(), in: CGRect(x: raster.x, y: doc.height - raster.y - raster.height,
                                                        width: raster.width, height: raster.height))
                ctx.restoreGState()
            }
        }

        private func drawImage(of group: CGContext, into ctx: CGContext, alpha: CGFloat, mode: CGBlendMode) throws {
            guard let image = group.makeImage() else { throw MDPError("could not create group image") }
            ctx.saveGState()
            ctx.setAlpha(alpha)
            ctx.setBlendMode(mode)
            ctx.draw(image, in: canvasRect)
            ctx.restoreGState()
        }

        /// The context's alpha channel as a DeviceGray image (white = opaque), for `clip(to:mask:)`.
        private func alphaMask(of ctx: CGContext) throws -> CGImage {
            guard let src = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw MDPError("no bitmap data") }
            let gray = NSMutableData(length: outW * outH)!
            let g = gray.mutableBytes.assumingMemoryBound(to: UInt8.self)
            for y in 0 ..< outH { // BGRA little-endian: alpha is byte 3
                let row = src + y * ctx.bytesPerRow
                for x in 0 ..< outW { g[y * outW + x] = row[x * 4 + 3] }
            }
            guard let img = CGImage(width: outW, height: outH, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: outW,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                                    provider: CGDataProvider(data: gray)!, decode: nil,
                                    shouldInterpolate: false, intent: .defaultIntent)
            else { throw MDPError("could not create mask") }
            return img
        }
    }

    static func blendMode(_ name: String) throws -> CGBlendMode {
        // Names seen in real files: normal, through (folders), mul, dark, diff, color, hue, softlight.
        // The rest follow the same short-name pattern; long forms are accepted too.
        switch name.lowercased() {
        case "normal", "through": return .normal
        case "mul", "multiply": return .multiply
        case "screen": return .screen
        case "overlay": return .overlay
        case "add": return .plusLighter
        case "dark", "darken": return .darken
        case "light", "lighten": return .lighten
        case "diff", "difference": return .difference
        case "excl", "exclusion": return .exclusion
        case "hardlight": return .hardLight
        case "softlight": return .softLight
        case "burn": return .colorBurn
        case "dodge": return .colorDodge
        case "hue": return .hue
        case "sat", "saturation": return .saturation
        case "color": return .color
        case "lum", "luminosity": return .luminosity
        default: throw MDPError("unsupported blend mode '\(name)'")
        }
    }

    private func chunkPayload(_ name: String) throws -> Data {
        guard let c = chunks[name] else { throw MDPError("missing chunk '\(name)'") }
        let payload = data.subdata(in: c.range)
        switch c.compression {
        case 0: return payload
        case 1: return try Self.inflate(payload, expected: c.rawLength)
        default: throw MDPError("unsupported chunk compression \(c.compression)")
        }
    }

    /// Decodes a tiled (`binType="2"`) 32bpp layer, cropped to the area its tiles cover.
    /// Returns nil for an empty layer (stored as just `tileCount = 0`).
    fileprivate func decodeLayer(_ l: MDPLayer) throws -> Raster? {
        guard !l.isRotatedText else { throw MDPError("rotated text layers are unsupported") }
        guard !l.masking else { throw MDPError("layers with masking=\"true\" are unsupported (meaning unconfirmed)") }
        guard l.binType == 2, let bin = l.bin else { throw MDPError("unsupported binType \(l.binType)") }
        let p = try chunkPayload(bin)
        guard p.count >= 4 else { throw MDPError("truncated layer") }
        let tileCount = Int(p.u32(0))
        if tileCount == 0 { return nil }
        guard p.count >= 8 else { throw MDPError("truncated layer") }
        let ts = Int(p.u32(4))
        guard (1 ... 4096).contains(ts) else { throw MDPError("bad tile size \(ts)") }

        // Pass 1: read the tile directory (positions in layer coordinates, zlib ranges).
        var tiles: [(x: Int, y: Int, range: Range<Int>)] = []
        var off = 8
        for _ in 0 ..< tileCount {
            guard off + 16 <= p.count else { throw MDPError("truncated tile") }
            let tx = Int(p.u32(off)), ty = Int(p.u32(off + 4)), method = p.u32(off + 8), length = Int(p.u32(off + 12))
            off += 16
            guard method == 0, off + length <= p.count else { throw MDPError("bad tile") }
            if tx * ts < l.width, ty * ts < l.height { tiles.append((tx * ts, ty * ts, off ..< off + length)) }
            off += length + (4 - length % 4) % 4 // tiles are 4-byte aligned
        }
        guard !tiles.isEmpty else { return nil }

        // Pass 2: inflate into a buffer covering just the tiles' bounding box.
        let minX = tiles.map(\.x).min()!, minY = tiles.map(\.y).min()!
        let maxX = min(l.width, tiles.map(\.x).max()! + ts), maxY = min(l.height, tiles.map(\.y).max()! + ts)
        let w = maxX - minX, h = maxY - minY
        guard w * h <= Self.maxPixels else { throw MDPError("layer too large") }
        let buffer = NSMutableData(length: w * h * 4)! // zero-filled = transparent
        let dst = buffer.mutableBytes
        for t in tiles {
            // `expected` makes non-32bpp tiles (8bpp/1bpp, unverified) fail here.
            let tile = try Self.inflate(p.subdata(in: t.range), expected: ts * ts * 4)
            let rowBytes = min(ts, maxX - t.x) * 4
            tile.withUnsafeBytes { src in
                for r in 0 ..< min(ts, maxY - t.y) {
                    (dst + ((t.y - minY + r) * w + (t.x - minX)) * 4)
                        .copyMemory(from: src.baseAddress! + r * ts * 4, byteCount: rowBytes)
                }
            }
        }
        return Raster(x: l.ofsx + minX, y: l.ofsy + minY, width: w, height: h, bytes: buffer)
    }

    /// zlib inflate. Compression's COMPRESSION_ZLIB is raw DEFLATE, so skip the 2-byte zlib header.
    static func inflate(_ src: Data, expected: Int) throws -> Data {
        guard src.count > 2 else { throw MDPError("empty zlib stream") }
        var out = Data(count: expected)
        let n = out.withUnsafeMutableBytes { dst in
            src.dropFirst(2).withUnsafeBytes { s in
                compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, expected,
                                          s.bindMemory(to: UInt8.self).baseAddress!, s.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n == expected else { throw MDPError("zlib stream decoded to \(n) bytes, expected \(expected)") }
        return out
    }
}

// MARK: - Raster (BGRA, straight alpha, top-down rows)

private struct Raster {
    let x, y: Int            // top-left position on the canvas
    let width, height: Int
    let bytes: NSMutableData // CFData-compatible, so CoreGraphics uses it without copying

    func image() throws -> CGImage {
        // .first + little-endian = B,G,R,A in memory, non-premultiplied.
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.first.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info,
                                provider: CGDataProvider(data: bytes)!, decode: nil,
                                shouldInterpolate: true, intent: .defaultIntent)
        else { throw MDPError("could not create layer image") }
        return img
    }
}

// MARK: - XML header

private struct XMLHeader {
    struct Attrs {
        var raw: [String: String] = [:]
        subscript(_ k: String) -> String? { raw[k] }
        func int(_ k: String, _ d: Int = 0) -> Int { raw[k].flatMap { Int($0) } ?? d }
        func bool(_ k: String, _ d: Bool = false) -> Bool { raw[k].map { $0 == "true" || $0 == "1" } ?? d }
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var canvas: Attrs?, thumb = Attrs(), layers: [Attrs] = []
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            switch name {
            case "Mdiapp": canvas = Attrs(raw: attributes)
            case "Thumb": thumb = Attrs(raw: attributes)
            case "Layer": layers.append(Attrs(raw: attributes))
            default: break
            }
        }
    }

    let canvas: Attrs, thumb: Attrs, layers: [Attrs]

    init(_ data: Data) throws {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), let canvas = delegate.canvas else { throw MDPError("bad XML header") }
        self.canvas = canvas
        thumb = delegate.thumb
        layers = delegate.layers
    }
}

private extension Data {
    /// Little-endian uint32 at a 0-based offset.
    func u32(_ offset: Int) -> UInt32 {
        withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
}
