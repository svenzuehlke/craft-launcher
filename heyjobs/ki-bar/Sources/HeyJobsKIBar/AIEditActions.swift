import Foundation
import CoreGraphics

/// "Markierung ändern" (FLUX.1 [pro] Fill) and "Bild bearbeiten" (Nano Banana).
/// Both put their result on a new layer above the active one; the original stays untouched.
enum AIEditActions {
    enum EditError: LocalizedError {
        case noDocument
        case noSelection
        case noPrompt
        case io(String)

        var errorDescription: String? {
            switch self {
            case .noDocument: return "In PhotoCraft ist kein Dokument geöffnet."
            case .noSelection: return "Keine Auswahl. Markiere zuerst den Bereich, der sich ändern soll."
            case .noPrompt: return "Bitte beschreibe im Textfeld, was passieren soll."
            case .io(let m): return m
            }
        }
    }

    static let fillLayerName = "KI: Markierung geändert"
    static let editLayerName = "KI: Bild bearbeitet"

    private struct Doc { let index: Int; let width: Int; let height: Int }

    // MARK: Markierung ändern

    static func fillSelection(prompt: String, progress: @escaping (String) -> Void) async throws {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { throw EditError.noPrompt }
        let files = try WorkFiles(prefix: "fill")
        defer { files.cleanUp() }

        progress("Lese Dokument und Auswahl …")
        let pc = PhotoCraftClient()
        try pc.connect()
        let doc = try activeDocument(pc)
        let info = try pc.run("document.inspect")
        guard info["hasSelection"] as? Bool == true else { pc.close(); throw EditError.noSelection }
        try pc.request("app.save", ["path": files.input.path])
        try exportSelectionMask(pc, doc: doc, to: files.mask)
        pc.close()

        guard let image = ImageTools.load(files.input), let maskImage = ImageTools.load(files.mask),
              let imagePNG = ImageTools.opaquePNG(image, width: doc.width, height: doc.height),
              let maskPNG = ImageTools.maskPNG(fromAlphaOf: maskImage, width: doc.width, height: doc.height) else {
            throw EditError.io("Bild oder Maske konnte nicht gelesen werden.")
        }

        progress("KI ändert die Markierung …")
        let result = try await FalClient.fill(image: imagePNG, mask: maskPNG, prompt: p)
        try writeResized(result, width: doc.width, height: doc.height, to: files.output)

        progress("Füge Ebene ein …")
        try insertLayer(from: files.output, into: doc, name: fillLayerName, maskToSelection: true)
        progress("Fertig: Ebene „\(fillLayerName)“")
    }

    // MARK: Bild bearbeiten

    static func editImage(prompt: String, progress: @escaping (String) -> Void) async throws {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { throw EditError.noPrompt }
        let files = try WorkFiles(prefix: "edit")
        defer { files.cleanUp() }

        progress("Lese Dokument …")
        let pc = PhotoCraftClient()
        try pc.connect()
        let doc = try activeDocument(pc)
        try pc.request("app.save", ["path": files.input.path])
        pc.close()

        guard let image = ImageTools.load(files.input),
              let imagePNG = ImageTools.opaquePNG(image, width: doc.width, height: doc.height) else {
            throw EditError.io("Export konnte nicht gelesen werden.")
        }

        progress("KI bearbeitet das Bild …")
        let result = try await FalClient.edit(image: imagePNG, prompt: p)
        try writeResized(result, width: doc.width, height: doc.height, to: files.output)

        progress("Füge Ebene ein …")
        try insertLayer(from: files.output, into: doc, name: editLayerName, maskToSelection: false)
        progress("Fertig: Ebene „\(editLayerName)“")
    }

    // MARK: Helpers

    private struct WorkFiles {
        let input: URL, mask: URL, output: URL

        init(prefix: String) throws {
            let work = PhotoCraftClient.agentFolder.appendingPathComponent("HeyJobs KI-Bar", isDirectory: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let stamp = UUID().uuidString.prefix(8)
            input = work.appendingPathComponent("\(prefix)-in-\(stamp).png")
            mask = work.appendingPathComponent("\(prefix)-mask-\(stamp).png")
            output = work.appendingPathComponent("\(prefix)-out-\(stamp).png")
        }

        func cleanUp() {
            for url in [input, mask, output] { try? FileManager.default.removeItem(at: url) }
        }
    }

    private static func activeDocument(_ pc: PhotoCraftClient) throws -> Doc {
        let session = try pc.run("session.inspect")
        guard let index = session["active"] as? Int,
              let docs = session["documents"] as? [[String: Any]],
              let doc = docs.first(where: { ($0["index"] as? Int) == index }),
              let width = doc["width"] as? Int, let height = doc["height"] as? Int else {
            throw EditError.noDocument
        }
        return Doc(index: index, width: width, height: height)
    }

    /// The selection as a PNG whose alpha is the selection: a temporary layer filled white inside
    /// the selection is copied into a new document, saved, and both are removed again. The
    /// selection itself stays as it was.
    private static func exportSelectionMask(_ pc: PhotoCraftClient, doc: Doc, to url: URL) throws {
        let made = try pc.run("layer.new.layer", ["name": "KI-Maske (temporär)"])
        guard let tempLayer = made["layer"] as? Int else { throw EditError.io("Maske konnte nicht angelegt werden.") }
        defer {
            _ = try? pc.run("document.activate", ["document": doc.index])
            _ = try? pc.run("layer.delete", ["layer": tempLayer])
        }
        try pc.run("edit.fill", ["contents": "white"])
        let dup = try pc.run("layer.duplicate", ["layer": tempLayer, "document": "new", "documentName": "KI-Maske"])
        guard let maskDoc = dup["document"] as? Int else { throw EditError.io("Maske konnte nicht kopiert werden.") }
        defer { _ = try? pc.run("file.close", ["document": maskDoc, "save": "discard"]) }
        try pc.run("document.activate", ["document": maskDoc])
        try pc.request("app.save", ["path": url.path])
    }

    private static func writeResized(_ data: Data, width: Int, height: Int, to url: URL) throws {
        guard let img = ImageTools.image(from: data),
              let png = ImageTools.opaquePNG(img, width: width, height: height) else {
            throw EditError.io("Ergebnis ist kein Bild.")
        }
        try png.write(to: url)
    }

    /// Opens `file`, copies it into the document as one layer, closes the helper. With
    /// `maskToSelection`, the new layer gets a mask from the (still active) selection.
    private static func insertLayer(from file: URL, into doc: Doc, name: String, maskToSelection: Bool) throws {
        let pc = PhotoCraftClient()
        try pc.connect()
        defer { pc.close() }
        try pc.request("app.open", ["path": file.path])
        let after = try pc.run("session.inspect")
        guard let helper = after["active"] as? Int, helper != doc.index else {
            throw EditError.io("Ergebnis konnte nicht geöffnet werden.")
        }
        let copied = try pc.run("layer.copyToDocument", ["document": doc.index, "source": helper, "name": name])
        try pc.run("file.close", ["document": helper, "save": "discard"])
        try pc.run("document.activate", ["document": doc.index])
        if maskToSelection {
            var params: [String: Any] = [:]
            if let id = copied["layer"] as? Int { params["layer"] = id }
            else if let ids = copied["layers"] as? [Int], let id = ids.first { params["layer"] = id }
            try pc.run("layer.layerMask.revealSelection", params)
        }
    }
}
