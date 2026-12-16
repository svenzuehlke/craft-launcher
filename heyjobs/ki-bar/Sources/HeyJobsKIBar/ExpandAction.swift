import Foundation
import CoreGraphics

/// "Bild erweitern": fills the transparent parts of the canvas with Bria Expand and puts the
/// result on a new layer in the open document, as Generative Expand does.
///
/// Flow: export the flattened document (app.save, a flat copy), find the area that has pixels,
/// send that area and its position to Bria, open the result, copy it into the document as one
/// layer at the same position, close the helper document.
enum ExpandAction {
    enum ExpandError: LocalizedError {
        case noDocument
        case nothingToFill
        case emptyCanvas
        case io(String)

        var errorDescription: String? {
            switch self {
            case .noDocument: return "In PhotoCraft ist kein Dokument geöffnet."
            case .nothingToFill: return "Keine transparente Fläche gefunden. Erweitere zuerst die Arbeitsfläche (Image › Canvas Size oder Crop-Werkzeug)."
            case .emptyCanvas: return "Das Dokument ist leer."
            case .io(let m): return m
            }
        }
    }

    static let layerName = "KI: Bild erweitert"

    static func run(prompt: String?, progress: @escaping (String) -> Void) async throws {
        let work = PhotoCraftClient.agentFolder.appendingPathComponent("HeyJobs KI-Bar", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let stamp = UUID().uuidString.prefix(8)
        let inURL = work.appendingPathComponent("expand-in-\(stamp).png")
        let outURL = work.appendingPathComponent("expand-out-\(stamp).png")
        defer {
            try? FileManager.default.removeItem(at: inURL)
            try? FileManager.default.removeItem(at: outURL)
        }

        // 1. Read the active document and export a flat copy.
        progress("Lese Dokument …")
        let pc = PhotoCraftClient()
        try pc.connect()
        let session = try pc.run("session.inspect")
        guard let docIndex = session["active"] as? Int,
              let docs = session["documents"] as? [[String: Any]],
              let doc = docs.first(where: { ($0["index"] as? Int) == docIndex }),
              let width = doc["width"] as? Int, let height = doc["height"] as? Int else {
            throw ExpandError.noDocument
        }
        try pc.request("app.save", ["path": inURL.path])
        pc.close()

        // 2. Where are the pixels?
        guard let image = ImageTools.load(inURL) else { throw ExpandError.io("Export konnte nicht gelesen werden.") }
        guard let box = ImageTools.opaqueBounds(of: image) else { throw ExpandError.emptyCanvas }
        if box.x == 0 && box.y == 0 && box.width == width && box.height == height {
            throw ExpandError.nothingToFill
        }
        guard let crop = image.cropping(to: CGRect(x: box.x, y: box.y, width: box.width, height: box.height)),
              let cropPNG = ImageTools.pngData(crop) else {
            throw ExpandError.io("Bildausschnitt konnte nicht erstellt werden.")
        }

        // 3. Generate.
        progress("KI erweitert das Bild …")
        let result = try await FalClient.expand(image: cropPNG, canvas: (width, height),
                                                location: (box.x, box.y), prompt: prompt)
        // Like Generative Expand: only the new area is visible, the original stays untouched.
        // The mask reaches a few pixels into the original for a seamless edge.
        guard let generated = ImageTools.image(from: result),
              let alpha = ImageTools.alphaPlane(image, width: width, height: height) else {
            throw ExpandError.io("Ergebnis ist kein Bild.")
        }
        let newArea = alpha.map { 255 - $0 }
        let soft = ChangeMask.blur(newArea, width, height, 3)
        let mask = zip(newArea, soft).map { UInt8(max(0, min(255, max($0, $1 * 2).rounded()))) }
        guard let png = ImageTools.pngWithAlpha(generated, mask: mask, width: width, height: height) else {
            throw ExpandError.io("Ergebnis ist kein Bild.")
        }
        try png.write(to: outURL)

        // 4. Bring it into the document as a new layer, named after the prompt when there is one.
        progress("Füge Ebene ein …")
        let p = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = p.isEmpty ? layerName : AIEditActions.layerName("erweitert, " + p)
        let pc2 = PhotoCraftClient()
        try pc2.connect()
        defer { pc2.close() }
        try pc2.request("app.open", ["path": outURL.path])
        let after = try pc2.run("session.inspect")
        guard let helperIndex = after["active"] as? Int, helperIndex != docIndex else {
            throw ExpandError.io("Ergebnis konnte nicht geöffnet werden.")
        }
        try pc2.run("layer.copyToDocument", [
            "document": docIndex,
            "source": helperIndex,
            "name": name,
        ])
        try pc2.run("file.close", ["document": helperIndex, "save": "discard"])
        // Closing a tab before ours shifts indices; ours comes first, so docIndex still holds.
        try pc2.run("document.activate", ["document": docIndex])
        progress("Fertig: Ebene „\(name)“")
    }
}
