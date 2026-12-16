import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum ImageTools {
    struct Box { let x: Int; let y: Int; let width: Int; let height: Int }

    static func load(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// Bounding box of all pixels that are not (almost) fully transparent.
    static func opaqueBounds(of image: CGImage, threshold: UInt8 = 8) -> Box? {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = y * w * 4
            for x in 0..<w where pixels[row + x * 4 + 3] > threshold {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        // CGContext rows start at the top here (data pointer = first row), matching document y.
        return Box(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// Re-encodes any image bytes as PNG (fal may return JPEG).
    static func toPNG(_ data: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return pngData(img)
    }

    static func image(from data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// `image` scaled to `width` x `height` over white, without transparency (the models
    /// expect an opaque picture).
    static func opaque(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    static func opaquePNG(_ image: CGImage, width: Int, height: Int) -> Data? {
        guard let out = opaque(image, width: width, height: height) else { return nil }
        return pngData(out)
    }

    // MARK: Aspect ratio

    /// The aspect ratios Nano Banana can return.
    static let modelRatios: [(name: String, value: Double)] = [
        ("21:9", 21.0 / 9), ("16:9", 16.0 / 9), ("3:2", 3.0 / 2), ("4:3", 4.0 / 3), ("5:4", 5.0 / 4),
        ("1:1", 1), ("4:5", 4.0 / 5), ("3:4", 3.0 / 4), ("2:3", 2.0 / 3), ("9:16", 9.0 / 16),
    ]

    /// An image padded with white to the closest ratio the model supports, and where the
    /// original sits inside it (top-left origin).
    struct Padded { let image: CGImage; let ratio: String; let inner: CGRect }

    /// Padding mirrors the picture's own edges (as the Photoshop plugin does): with a plain
    /// border the model tends to zoom or shift the content.
    static func padToModelRatio(_ image: CGImage) -> Padded? {
        let w = image.width, h = image.height
        let a = Double(w) / Double(h)
        guard let best = modelRatios.min(by: { abs(log($0.value / a)) < abs(log($1.value / a)) }) else { return nil }
        var pw = w, ph = h
        if best.value > a { pw = max(w, Int((Double(h) * best.value).rounded())) }
        else { ph = max(h, Int((Double(w) / best.value).rounded())) }
        let ox = (pw - w) / 2, oy = (ph - h) / 2
        guard let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
        ctx.interpolationQuality = .high
        // CGContext draws from the bottom left; `inner` is kept in top-left coordinates.
        let y0 = CGFloat(ph - oy - h)
        let fw = CGFloat(w), fh = CGFloat(h), fx = CGFloat(ox)
        if pw > w {
            // Left and right: the picture flipped horizontally against each side.
            for (clip, t) in [(CGRect(x: 0, y: 0, width: fx, height: CGFloat(ph)), fx),
                              (CGRect(x: fx + fw, y: 0, width: CGFloat(pw) - fx - fw, height: CGFloat(ph)), fx + 2 * fw)] {
                ctx.saveGState()
                ctx.clip(to: clip)
                ctx.translateBy(x: t, y: 0)
                ctx.scaleBy(x: -1, y: 1)
                ctx.draw(image, in: CGRect(x: 0, y: y0, width: fw, height: fh))
                ctx.restoreGState()
            }
        }
        if ph > h {
            // Below and above: the picture flipped vertically against each side.
            for (clip, t) in [(CGRect(x: 0, y: 0, width: CGFloat(pw), height: y0), y0),
                              (CGRect(x: 0, y: y0 + fh, width: CGFloat(pw), height: CGFloat(ph) - y0 - fh), y0 + 2 * fh)] {
                ctx.saveGState()
                ctx.clip(to: clip)
                ctx.translateBy(x: 0, y: t)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(image, in: CGRect(x: fx, y: 0, width: fw, height: fh))
                ctx.restoreGState()
            }
        }
        ctx.draw(image, in: CGRect(x: fx, y: y0, width: fw, height: fh))
        guard let padded = ctx.makeImage() else { return nil }
        return Padded(image: padded, ratio: best.name, inner: CGRect(x: ox, y: oy, width: w, height: h))
    }

    /// The model's answer scaled back to the padded size and cut to the original's area, so
    /// nothing is stretched and the content lines up with the document.
    static func unpad(_ result: CGImage, _ padded: Padded) -> CGImage? {
        guard let scaled = opaque(result, width: padded.image.width, height: padded.image.height) else { return nil }
        return scaled.cropping(to: padded.inner)
    }

    /// `image` placed at `rect` (top-left origin) on a transparent canvas of the given size.
    static func placedPNG(_ image: CGImage, at rect: CGRect, width: Int, height: Int) -> Data? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height))
        guard let out = ctx.makeImage() else { return nil }
        return pngData(out)
    }

    /// A black-and-white mask from the alpha of `image`: white where it has pixels (the area
    /// to change), black elsewhere.
    static func maskPNG(fromAlphaOf image: CGImage, width: Int, height: Int) -> Data? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var gray = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) { gray[i] = pixels[i * 4 + 3] }
        let made: CGImage? = gray.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            return ctx.makeImage()
        }
        guard let mask = made else { return nil }
        return pngData(mask)
    }

    /// The alpha of `image` scaled to `width` x `height`, 0-255 per pixel (top row first).
    static func alphaPlane(_ image: CGImage, width: Int, height: Int) -> [Float]? {
        var px = [UInt8](repeating: 0, count: width * height * 4)
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }
        return (0..<(width * height)).map { Float(px[$0 * 4 + 3]) }
    }

    /// Whether `image` has pixels that are not fully opaque (an extended, empty canvas area).
    static func hasTransparency(_ image: CGImage) -> Bool {
        let w = min(image.width, 512), h = min(image.height, 512)
        guard let a = alphaPlane(image, width: w, height: h) else { return false }
        return a.contains { $0 < 250 }
    }

    /// `image` at `width` x `height` with `mask` (0-255, top row first) as its alpha.
    static func pngWithAlpha(_ image: CGImage, mask: [UInt8], width: Int, height: Int) -> Data? {
        guard mask.count == width * height else { return nil }
        var px = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        for i in 0..<(width * height) {
            let m = UInt32(mask[i]), p = i * 4
            // The drawn pixels may already carry alpha; the mask can only lower it.
            let a = min(UInt32(px[p + 3]), m)
            let scale = px[p + 3] == 0 ? 0 : a * 255 / UInt32(px[p + 3])
            px[p] = UInt8((UInt32(px[p]) * scale + 127) / 255)
            px[p + 1] = UInt8((UInt32(px[p + 1]) * scale + 127) / 255)
            px[p + 2] = UInt8((UInt32(px[p + 2]) * scale + 127) / 255)
            px[p + 3] = UInt8(a)
        }
        let out: CGImage? = px.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
        guard let image = out else { return nil }
        return pngData(image)
    }
}
