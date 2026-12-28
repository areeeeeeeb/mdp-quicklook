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
    var bin: String?   // nil for folders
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
            MDPLayer(id: a.int("id", -1), parentId: a.int("parentId", -1), name: a["name"] ?? "",
                     mode: a["mode"] ?? "normal", alpha: a.int("alpha", 255),
                     visible: a.bool("visible", true), clipping: a.bool("clipping"), masking: a.bool("masking"),
                     ofsx: a.int("ofsx"), ofsy: a.int("ofsy"), width: a.int("width"), height: a.int("height"),
                     binType: a.int("binType", -1), bin: a["bin"])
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
        return try Raster(width: thumbWidth, height: thumbHeight, bytes: bytes.prefix(thumbWidth * thumbHeight * 4)).image()
    }

    /// Composites all visible layers, scaled so the long side is ≤ `maxPixelSize`.
    /// Throws for anything it can't render faithfully.
    func composite(maxPixelSize: Int? = nil) throws -> CGImage {
        guard width * height <= Self.maxPixels else { throw MDPError("canvas too large") }
        let scale = maxPixelSize.map { min(1, Double($0) / Double(max(width, height))) } ?? 1
        let outW = max(1, Int((Double(width) * scale).rounded()))
        let outH = max(1, Int((Double(height) * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw MDPError("could not create bitmap") }
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(outW) / CGFloat(width), y: CGFloat(outH) / CGFloat(height))

        if !checkerBG { // Assumption: checkerBG == true means "transparent background".
            ctx.setFillColor(red: CGFloat(bgColor.r) / 255, green: CGFloat(bgColor.g) / 255, blue: CGFloat(bgColor.b) / 255, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }

        // Group each non-clipping layer with the clipping layers stacked directly above it.
        var groups: [(base: MDPLayer, clips: [MDPLayer])] = []
        for layer in layers where layer.bin != nil {
            if layer.clipping, !groups.isEmpty { groups[groups.count - 1].clips.append(layer) }
            else if !layer.clipping { groups.append((layer, [])) }
        }

        for (base, clips) in groups {
            guard let baseAlpha = effectiveAlpha(base) else { continue }
            let raster = try decodeLayer(base)
            ctx.saveGState()
            ctx.setAlpha(baseAlpha)
            ctx.setBlendMode(try Self.blendMode(base.mode))
            let visibleClips = clips.filter { effectiveAlpha($0) != nil }
            if visibleClips.isEmpty {
                ctx.draw(try raster.image(), in: rect(base))
            } else {
                // Clipping layers only show where the base layer has alpha.
                let mask = try raster.alphaMask()
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                ctx.setAlpha(1)
                ctx.setBlendMode(.normal)
                ctx.draw(try raster.image(), in: rect(base))
                for clip in visibleClips {
                    ctx.saveGState()
                    ctx.clip(to: rect(base), mask: mask)
                    ctx.setAlpha(effectiveAlpha(clip)!)
                    ctx.setBlendMode(try Self.blendMode(clip.mode))
                    ctx.draw(try decodeLayer(clip).image(), in: rect(clip))
                    ctx.restoreGState()
                }
                ctx.endTransparencyLayer()
            }
            ctx.restoreGState()
        }
        guard let out = ctx.makeImage() else { throw MDPError("could not create image") }
        return out
    }

    /// The embedded thumbnail when it's big enough, else a full composite; thumbnail on any failure.
    func bestImage(maxPixelSize: Int) -> CGImage? {
        if maxPixelSize <= max(thumbWidth, thumbHeight), let t = try? thumbnail() { return t }
        return (try? composite(maxPixelSize: maxPixelSize)) ?? (try? thumbnail())
    }

    // MARK: - Internals

    /// Layer rect in CoreGraphics' bottom-left canvas coordinates.
    private func rect(_ l: MDPLayer) -> CGRect {
        CGRect(x: l.ofsx, y: height - l.ofsy - l.height, width: l.width, height: l.height)
    }

    /// Opacity after applying folder ancestry, or nil if the layer (or a parent folder) is hidden.
    private func effectiveAlpha(_ layer: MDPLayer) -> CGFloat? {
        var alpha = CGFloat(layer.alpha) / 255
        var current: MDPLayer? = layer
        for _ in 0 ..< 64 { // depth limit guards against parentId cycles
            guard let l = current else { break }
            guard l.visible else { return nil }
            if l.id != layer.id { alpha *= CGFloat(l.alpha) / 255 }
            current = l.parentId >= 0 ? layers.first { $0.id == l.parentId } : nil
        }
        return alpha
    }

    static func blendMode(_ name: String) throws -> CGBlendMode {
        // Only "normal" is verified against a real file; the rest are the app's UI names.
        switch name.lowercased() {
        case "normal": return .normal
        case "multiply": return .multiply
        case "screen": return .screen
        case "overlay": return .overlay
        case "add": return .plusLighter
        case "darken": return .darken
        case "lighten": return .lighten
        case "difference": return .difference
        case "exclusion": return .exclusion
        case "hardlight": return .hardLight
        case "softlight": return .softLight
        case "burn": return .colorBurn
        case "dodge": return .colorDodge
        case "hue": return .hue
        case "saturation": return .saturation
        case "color": return .color
        case "luminosity": return .luminosity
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

    /// Decodes a tiled (`binType="2"`) 32bpp layer.
    private func decodeLayer(_ l: MDPLayer) throws -> Raster {
        guard !l.masking else { throw MDPError("layers with masking=\"true\" are unsupported (meaning unconfirmed)") }
        guard l.binType == 2, let bin = l.bin else { throw MDPError("unsupported binType \(l.binType)") }
        guard l.width > 0, l.height > 0, l.width * l.height <= Self.maxPixels else { throw MDPError("bad layer size") }
        let p = try chunkPayload(bin)
        guard p.count >= 8 else { throw MDPError("truncated layer") }
        let tileCount = Int(p.u32(0)), ts = Int(p.u32(4))
        guard (1 ... 4096).contains(ts) else { throw MDPError("bad tile size \(ts)") }

        var raster = Raster(width: l.width, height: l.height, bytes: Data(count: l.width * l.height * 4)) // transparent
        var off = 8
        for _ in 0 ..< tileCount {
            guard off + 16 <= p.count else { throw MDPError("truncated tile") }
            let tx = Int(p.u32(off)), ty = Int(p.u32(off + 4)), method = p.u32(off + 8), length = Int(p.u32(off + 12))
            off += 16
            guard method == 0, off + length <= p.count else { throw MDPError("bad tile") }
            // `expected` makes non-32bpp tiles (8bpp/1bpp, unverified) fail here.
            let tile = try Self.inflate(p.subdata(in: off ..< off + length), expected: ts * ts * 4)
            off += length + (4 - length % 4) % 4 // tiles are 4-byte aligned

            let x0 = tx * ts, y0 = ty * ts
            guard x0 < l.width, y0 < l.height else { continue }
            let rowBytes = min(ts, l.width - x0) * 4
            raster.bytes.withUnsafeMutableBytes { dst in
                tile.withUnsafeBytes { src in
                    for r in 0 ..< min(ts, l.height - y0) {
                        (dst.baseAddress! + ((y0 + r) * l.width + x0) * 4)
                            .copyMemory(from: src.baseAddress! + r * ts * 4, byteCount: rowBytes)
                    }
                }
            }
        }
        return raster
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
    let width, height: Int
    var bytes: Data

    func image() throws -> CGImage {
        // .first + little-endian = B,G,R,A in memory, non-premultiplied.
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.first.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info,
                                provider: CGDataProvider(data: bytes as CFData)!, decode: nil,
                                shouldInterpolate: true, intent: .defaultIntent)
        else { throw MDPError("could not create layer image") }
        return img
    }

    /// Alpha channel as a DeviceGray image (white = opaque), for `CGContext.clip(to:mask:)`.
    func alphaMask() throws -> CGImage {
        let gray = bytes.withUnsafeBytes { src in Data((0 ..< width * height).map { src[$0 * 4 + 3] }) }
        guard let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                                provider: CGDataProvider(data: gray as CFData)!, decode: nil,
                                shouldInterpolate: true, intent: .defaultIntent)
        else { throw MDPError("could not create mask") }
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
