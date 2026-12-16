import Foundation
import CoreGraphics

/// Nano Banana often changes the whole picture slightly (colour, noise, fine detail). As in the
/// Photoshop plugin, this finds the areas that clearly changed (hands, arms, …) and builds a very
/// soft mask from them, so everywhere else the original stays exactly as it was.
enum ChangeMask {
    static let analysisEdge = 512        // analysed on a reduced copy
    static let threshold: Float = 22     // minimum difference (0-255)

    /// The result with an alpha channel that shows only what changed. When almost nothing
    /// changed (< 0.1 % of the picture), the whole result is returned unmasked.
    static func maskedResultPNG(original: CGImage, result: CGImage, width W: Int, height H: Int) -> Data? {
        let f = min(1.0, Double(analysisEdge) / Double(max(W, H)))
        let mw = max(8, Int((Double(W) * f).rounded())), mh = max(8, Int((Double(H) * f).rounded()))
        let n = mw * mh
        guard var a = rgb(original, mw, mh), var b = rgb(result, mw, mh) else { return nil }
        for c in 0..<3 { a[c] = blur(a[c], mw, mh, 1.2); b[c] = blur(b[c], mw, mh, 1.2) }

        // Take out a global colour shift (the model often nudges brightness or tint).
        var shift = [Float](repeating: 0, count: 3)
        for c in 0..<3 { for i in 0..<n { shift[c] += b[c][i] - a[c][i] }; shift[c] /= Float(n) }
        var diff = [Float](repeating: 0, count: n)
        for i in 0..<n {
            var d: Float = 0
            for c in 0..<3 { d = max(d, abs(b[c][i] - a[c][i] - shift[c])) }
            diff[i] = min(255, d)
        }
        // Threshold: a fixed minimum, higher when the whole result is "noisy".
        let median = diff.sorted()[n / 2]
        let thr = max(threshold, median * 3)
        var t = diff.map { $0 > thr ? Float(255) : 0 }

        // Drop single outliers, grow the areas, then let them fade out very softly.
        let side = Float(max(mw, mh))
        t = blur(t, mw, mh, 1.5).map { $0 > 140 ? 255 : 0 }
        t = blur(t, mw, mh, side * 0.025).map { $0 > 12 ? 255 : 0 }
        // Fully visible inside, soft only towards the outside (narrow areas like arms too).
        let soft = blur(t, mw, mh, side * 0.03).map { min(255, $0 * 2) }

        let covered = soft.filter { $0 > 127 }.count
        let coverage = Double(covered) / Double(n)
        guard let full = ImageTools.opaque(result, width: W, height: H) else { return nil }
        if coverage < 0.001 { return ImageTools.pngData(full) }

        // Scale the mask up and use it as the result's alpha.
        var small = soft.map { UInt8(max(0, min(255, $0.rounded()))) }
        guard let maskSmall: CGImage = small.withUnsafeMutableBytes({ buf in
            CGContext(data: buf.baseAddress, width: mw, height: mh, bitsPerComponent: 8, bytesPerRow: mw,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage()
        }) else { return nil }
        var mask = [UInt8](repeating: 0, count: W * H)
        let maskOK: Bool = mask.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(maskSmall, in: CGRect(x: 0, y: 0, width: W, height: H))
            return true
        }
        guard maskOK else { return nil }

        return ImageTools.pngWithAlpha(full, mask: mask, width: W, height: H)
    }

    /// The three colour planes of `image` scaled to `w` x `h`, as floats 0-255.
    private static func rgb(_ image: CGImage, _ w: Int, _ h: Int) -> [[Float]]? {
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var planes = [[Float]](repeating: [Float](repeating: 0, count: w * h), count: 3)
        for i in 0..<(w * h) { for c in 0..<3 { planes[c][i] = Float(px[i * 4 + c]) } }
        return planes
    }

    /// Gaussian blur approximated by three box blurs (separable, edges clamped).
    static func blur(_ src: [Float], _ w: Int, _ h: Int, _ sigma: Float) -> [Float] {
        guard sigma >= 0.3 else { return src }
        // Box sizes for three passes (Ivan Kutskir's boxes-for-gauss).
        let n: Float = 3
        let wIdeal = (12 * sigma * sigma / n + 1).squareRoot()
        var wl = Int(wIdeal.rounded(.down)); if wl % 2 == 0 { wl -= 1 }
        let wu = wl + 2
        let mIdeal = (12 * sigma * sigma - n * Float(wl * wl) - 4 * n * Float(wl) - 3 * n) / (-4 * Float(wl) - 4)
        let m = Int(mIdeal.rounded())
        var out = src
        for pass in 0..<3 {
            let r = ((pass < m ? wl : wu) - 1) / 2
            if r < 1 { continue }
            out = boxH(out, w, h, r)
            out = boxV(out, w, h, r)
        }
        return out
    }

    private static func boxH(_ s: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        var o = [Float](repeating: 0, count: s.count)
        let inv = 1 / Float(2 * r + 1)
        for y in 0..<h {
            let row = y * w
            var acc: Float = 0
            for k in -r...r { acc += s[row + min(w - 1, max(0, k))] }
            for x in 0..<w {
                o[row + x] = acc * inv
                acc += s[row + min(w - 1, x + r + 1)] - s[row + max(0, x - r)]
            }
        }
        return o
    }

    private static func boxV(_ s: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        var o = [Float](repeating: 0, count: s.count)
        let inv = 1 / Float(2 * r + 1)
        for x in 0..<w {
            var acc: Float = 0
            for k in -r...r { acc += s[min(h - 1, max(0, k)) * w + x] }
            for y in 0..<h {
                o[y * w + x] = acc * inv
                acc += s[min(h - 1, y + r + 1) * w + x] - s[max(0, y - r) * w + x]
            }
        }
        return o
    }
}
