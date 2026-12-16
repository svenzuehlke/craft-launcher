import Foundation

/// Calls fal.ai models. The key lives in the macOS Keychain (entered once in the KI-Bar settings).
enum FalClient {
    enum FalError: LocalizedError {
        case noKey
        case http(Int, String)
        case badResponse

        var errorDescription: String? {
            switch self {
            case .noKey: return "Kein fal.ai-Key hinterlegt. Bitte in den Einstellungen der KI-Bar eintragen."
            case .http(let code, let body): return "fal.ai-Fehler \(code): \(body.prefix(300))"
            case .badResponse: return "fal.ai hat kein Bild zurückgegeben."
            }
        }
    }

    static let expandModel = "bria/fibo-edit-1.5/expand"

    /// Bria Fibo Edit 1.5 Expand: places `image` at `location` on a canvas of `canvas` pixels
    /// and generates the rest. Returns the finished image (PNG/JPEG bytes).
    static func expand(image: Data, canvas: (Int, Int), location: (Int, Int), prompt: String?) async throws -> Data {
        var body: [String: Any] = [
            "image_url": "data:image/png;base64," + image.base64EncodedString(),
            "canvas_size": [canvas.0, canvas.1],
            "original_image_location": [location.0, location.1],
            "sync_mode": false,
        ]
        if let p = prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            body["prompt"] = p
        }
        let result = try await call(model: expandModel, body: body)
        guard let img = result["image"] as? [String: Any], let urlString = img["url"] as? String else {
            throw FalError.badResponse
        }
        return try await download(urlString)
    }


    static let fillModel = "fal-ai/flux-pro/v1/fill"
    static let editModel = "fal-ai/nano-banana-pro/edit"

    /// FLUX.1 [pro] Fill: regenerates the white part of `mask` in `image` from `prompt`.
    static func fill(image: Data, mask: Data, prompt: String) async throws -> Data {
        let body: [String: Any] = [
            "image_url": "data:image/png;base64," + image.base64EncodedString(),
            "mask_url": "data:image/png;base64," + mask.base64EncodedString(),
            "prompt": prompt,
            "output_format": "png",
            "sync_mode": false,
        ]
        return try await firstImage(try await call(model: fillModel, body: body))
    }

    static let nanoBanana3Model = "google/nano-banana-3/edit"

    /// Nano Banana Pro or Nano Banana 3: edits `image` as `prompt` describes. Nano Banana 3
    /// also takes `mask` (white = editable, same size as the image).
    /// The smallest resolution tier at least as large as `longestSide`, so the answer is never
    /// scaled up (blurry) and never far larger than needed (cost, time). Nano Banana Pro stops
    /// at 4K, Nano Banana 3 goes up to 8K.
    static func resolution(forLongestSide side: Int, nanoBanana3: Bool) -> String {
        if side <= 1024 { return "1K" }
        if side <= 2048 { return "2K" }
        if side <= 4096 || !nanoBanana3 { return "4K" }
        return "8K"
    }

    static func edit(image: Data, prompt: String, aspectRatio: String, longestSide: Int, mask: Data? = nil,
                     nanoBanana3: Bool = false) async throws -> Data {
        var body: [String: Any] = [
            "image_urls": ["data:image/png;base64," + image.base64EncodedString()],
            "prompt": prompt,
            "num_images": 1,
            "aspect_ratio": aspectRatio,
            "resolution": resolution(forLongestSide: longestSide, nanoBanana3: nanoBanana3),
            "output_format": "png",
        ]
        if nanoBanana3, let mask { body["mask_url"] = "data:image/png;base64," + mask.base64EncodedString() }
        return try await firstImage(try await call(model: nanoBanana3 ? nanoBanana3Model : editModel, body: body))
    }

    static let briaEditModel = "bria/fibo-edit-1.5/edit"

    /// Bria Fibo Edit 1.5 (commercial use allowed): follows `instruction`; with `mask`, only
    /// the white part is regenerated and the answer keeps the image's own size.
    static func briaEdit(image: Data, mask: Data?, instruction: String) async throws -> Data {
        var body: [String: Any] = [
            "image_urls": ["data:image/png;base64," + image.base64EncodedString()],
            "instruction": instruction,
        ]
        if let mask { body["mask_url"] = "data:image/png;base64," + mask.base64EncodedString() }
        return try await firstImage(try await call(model: briaEditModel, body: body))
    }

    private static func firstImage(_ result: [String: Any]) async throws -> Data {
        if let images = result["images"] as? [[String: Any]], let url = images.first?["url"] as? String {
            return try await download(url)
        }
        if let img = result["image"] as? [String: Any], let url = img["url"] as? String {
            return try await download(url)
        }
        throw FalError.badResponse
    }

    private static func call(model: String, body: [String: Any]) async throws -> [String: Any] {
        guard let key = Keychain.falKey, !key.isEmpty else { throw FalError.noKey }
        var req = URLRequest(url: URL(string: "https://fal.run/\(model)")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("Key \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw FalError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FalError.badResponse
        }
        return obj
    }

    private static func download(_ urlString: String) async throws -> Data {
        if urlString.hasPrefix("data:"), let comma = urlString.firstIndex(of: ",") {
            guard let d = Data(base64Encoded: String(urlString[urlString.index(after: comma)...])) else {
                throw FalError.badResponse
            }
            return d
        }
        guard let url = URL(string: urlString) else { throw FalError.badResponse }
        let (data, _) = try await URLSession.shared.data(from: url)
        return data
    }
}
