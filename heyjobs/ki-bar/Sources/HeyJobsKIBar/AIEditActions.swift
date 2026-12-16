import Foundation
import CoreGraphics

/// "Markierung ändern" and "Bild bearbeiten" with Nano Banana (resolution matched to the image) or Bria, which follow instructions
/// such as "remove the hands". The result goes on a new layer named after the prompt; the
/// original stays untouched below it.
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

    /// The model picker, as in Photoshop: a commercially safe model or a partner model.
    enum Model: String, CaseIterable, Identifiable {
        case bria
        case nanoBananaPro
        case nanoBanana3

        var id: String { rawValue }
        var title: String {
            switch self {
            case .bria: return "Bria"
            case .nanoBananaPro: return "Nano Banana Pro"
            case .nanoBanana3: return "Nano Banana 3"
            }
        }
        var detail: String {
            switch self {
            case .bria: return "Kommerziell sicher, lizenzierte Trainingsdaten"
            case .nanoBananaPro: return "Partnermodell von Google, sehr gut bei Anweisungen"
            case .nanoBanana3: return "Neuestes Google-Modell, beste Qualität, nimmt die Auswahl als Maske"
            }
        }
    }

    /// What an empty prompt means on a selection, as Photoshop's Generative Fill without a prompt.
    static let removePrompt = "Remove the content of this area completely and fill it so it blends seamlessly with its surroundings. Keep everything else exactly as it is."
    static let fillPrompt = "Fill this area so it blends seamlessly with its surroundings, matching light, colour, texture and perspective."

    enum Situation { case expandCanvas, selectionOnPicture, wholePicture }

    /// Looks at the document: a selection that reaches into empty (transparent) canvas, or no
    /// selection but empty canvas, is an expansion; a selection on pixels changes only that
    /// selection; otherwise it is the whole picture.
    static func situation() throws -> Situation {
        let pc = PhotoCraftClient()
        try pc.connect()
        defer { pc.close() }
        let info = try pc.run("document.inspect")
        let doc = try activeDocument(pc)
        var selection: CGRect?
        if info["hasSelection"] as? Bool == true, let b = info["selectionBounds"] as? [NSNumber], b.count == 4 {
            selection = CGRect(x: b[0].doubleValue, y: b[1].doubleValue, width: b[2].doubleValue, height: b[3].doubleValue)
        }
        try FileManager.default.createDirectory(at: WorkFolder.url, withIntermediateDirectories: true)
        let url = WorkFolder.url.appendingPathComponent("probe-\(UUID().uuidString.prefix(8)).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try pc.request("app.save", ["path": url.path])
        let alpha = ImageTools.load(url).flatMap { ImageTools.alphaPlane($0, width: doc.width, height: doc.height) }

        func emptyPixels(in rect: CGRect?) -> Bool {
            guard let alpha else { return false }
            let canvas = CGRect(x: 0, y: 0, width: doc.width, height: doc.height)
            let r = (rect ?? canvas).intersection(canvas).integral
            guard !r.isNull, r.width > 0, r.height > 0 else { return false }
            let step = max(1, Int(max(r.width, r.height)) / 256)
            for y in stride(from: Int(r.minY), to: Int(r.maxY), by: step) {
                for x in stride(from: Int(r.minX), to: Int(r.maxX), by: step) where alpha[y * doc.width + x] < 250 {
                    return true
                }
            }
            return false
        }

        if let sel = selection { return emptyPixels(in: sel) ? .expandCanvas : .selectionOnPicture }
        return emptyPixels(in: nil) ? .expandCanvas : .wholePicture
    }

    /// "Erweitern": Bria, with or without a prompt.
    static func expand(prompt: String, progress: @escaping (String) -> Void) async throws {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        switch try situation() {
        case .expandCanvas:
            try await ExpandAction.run(prompt: p, progress: progress)
        case .selectionOnPicture:
            try await fillSelection(prompt: p.isEmpty ? fillPrompt : p, model: .bria,
                                    layerTitle: p.isEmpty ? "Auswahl gefüllt" : p, progress: progress)
        case .wholePicture:
            throw EditError.io("Nichts zu erweitern. Vergrößere die Arbeitsfläche oder markiere einen Bereich.")
        }
    }

    /// "Bearbeiten": Nano Banana Pro, on the selection (no prompt: remove its content) or on the
    /// whole picture.
    static func edit(prompt: String, model: Model, progress: @escaping (String) -> Void) async throws {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let pc = PhotoCraftClient()
        try pc.connect()
        let info = try pc.run("document.inspect")
        pc.close()
        if info["hasSelection"] as? Bool == true {
            try await fillSelection(prompt: p.isEmpty ? removePrompt : p, model: model,
                                    layerTitle: p.isEmpty ? "entfernt" : p, progress: progress)
        } else {
            try await editImage(prompt: p, model: model, progress: progress)
        }
    }

    /// Layer name for a result: the prompt, so it stays readable in the Layers panel.
    static func layerName(_ prompt: String) -> String {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let short = p.count > 80 ? String(p.prefix(79)) + "…" : p
        return "KI: \(short)"
    }

    private struct Doc { let index: Int; let width: Int; let height: Int }

    // MARK: Markierung ändern

    /// Sends the area around the selection (with some context) to Nano Banana, puts the answer
    /// back in place and masks the new layer to the selection.
    static func fillSelection(prompt: String, model: Model, layerTitle: String? = nil,
                              progress: @escaping (String) -> Void) async throws {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { throw EditError.noPrompt }
        let files = try WorkFiles(prefix: "fill")
        defer { files.cleanUp() }

        progress("Lese Dokument und Auswahl …")
        let pc = PhotoCraftClient()
        try pc.connect()
        let doc = try activeDocument(pc)
        let info = try pc.run("document.inspect")
        guard info["hasSelection"] as? Bool == true,
              let b = info["selectionBounds"] as? [NSNumber], b.count == 4 else {
            pc.close(); throw EditError.noSelection
        }
        try pc.request("app.save", ["path": files.input.path])
        if model != .nanoBananaPro { try exportSelectionMask(pc, doc: doc, to: files.mask) }
        pc.close()

        // The selection plus a margin of context, inside the canvas.
        let sel = CGRect(x: b[0].doubleValue, y: b[1].doubleValue, width: b[2].doubleValue, height: b[3].doubleValue)
        let margin = max(64, max(sel.width, sel.height) * 0.35)
        let area = sel.insetBy(dx: -margin, dy: -margin)
            .intersection(CGRect(x: 0, y: 0, width: doc.width, height: doc.height)).integral

        guard let image = ImageTools.load(files.input),
              let full = ImageTools.opaque(image, width: doc.width, height: doc.height),
              let crop = full.cropping(to: area) else {
            throw EditError.io("Bildausschnitt konnte nicht erstellt werden.")
        }

        progress("KI ändert die Markierung (\(model.title)) …")
        let back: CGImage
        switch model {
        case .nanoBananaPro:
            guard let padded = ImageTools.padToModelRatio(crop), let upload = ImageTools.pngData(padded.image) else {
                throw EditError.io("Bildausschnitt konnte nicht erstellt werden.")
            }
            let result = try await FalClient.edit(image: upload, prompt: p, aspectRatio: padded.ratio,
                                                  longestSide: max(padded.image.width, padded.image.height))
            guard let answer = ImageTools.image(from: result), let b = ImageTools.unpad(answer, padded) else {
                throw EditError.io("Ergebnis ist kein Bild.")
            }
            back = b
        case .nanoBanana3:
            // The mask must match the image: send the crop as it is, with the selection as mask.
            guard let upload = ImageTools.pngData(crop),
                  let maskImage = ImageTools.load(files.mask),
                  let maskCrop = maskImage.cropping(to: area),
                  let maskPNG = ImageTools.maskPNG(fromAlphaOf: maskCrop, width: crop.width, height: crop.height) else {
                throw EditError.io("Maske konnte nicht erstellt werden.")
            }
            let result = try await FalClient.edit(image: upload, prompt: p, aspectRatio: "auto",
                                                  longestSide: max(crop.width, crop.height), mask: maskPNG, nanoBanana3: true)
            guard let answer = ImageTools.image(from: result),
                  let b = ImageTools.opaque(answer, width: crop.width, height: crop.height) else {
                throw EditError.io("Ergebnis ist kein Bild.")
            }
            back = b
        case .bria:
            guard let upload = ImageTools.pngData(crop),
                  let maskImage = ImageTools.load(files.mask),
                  let maskCrop = maskImage.cropping(to: area),
                  let maskPNG = ImageTools.maskPNG(fromAlphaOf: maskCrop, width: crop.width, height: crop.height) else {
                throw EditError.io("Maske konnte nicht erstellt werden.")
            }
            let result = try await FalClient.briaEdit(image: upload, mask: maskPNG, instruction: p)
            guard let answer = ImageTools.image(from: result),
                  let b = ImageTools.opaque(answer, width: crop.width, height: crop.height) else {
                throw EditError.io("Ergebnis ist kein Bild.")
            }
            back = b
        }
        guard let png = ImageTools.placedPNG(back, at: area, width: doc.width, height: doc.height) else {
            throw EditError.io("Ergebnis ist kein Bild.")
        }
        try png.write(to: files.output)

        progress("Füge Ebene ein …")
        let name = layerName(layerTitle ?? p)
        try insertLayer(from: files.output, into: doc, name: name, maskToSelection: true)
        progress("Fertig: Ebene „\(name)“")
    }

    // MARK: Bild bearbeiten

    static func editImage(prompt: String, model: Model, progress: @escaping (String) -> Void) async throws {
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
              let full = ImageTools.opaque(image, width: doc.width, height: doc.height) else {
            throw EditError.io("Export konnte nicht gelesen werden.")
        }

        progress("KI bearbeitet das Bild (\(model.title)) …")
        let back: CGImage
        switch model {
        case .nanoBananaPro, .nanoBanana3:
            guard let padded = ImageTools.padToModelRatio(full), let upload = ImageTools.pngData(padded.image) else {
                throw EditError.io("Export konnte nicht gelesen werden.")
            }
            let result = try await FalClient.edit(image: upload, prompt: p, aspectRatio: padded.ratio,
                                                  longestSide: max(padded.image.width, padded.image.height),
                                                  nanoBanana3: model == .nanoBanana3)
            guard let answer = ImageTools.image(from: result), let b = ImageTools.unpad(answer, padded) else {
                throw EditError.io("Ergebnis ist kein Bild.")
            }
            back = b
        case .bria:
            // Bria keeps the picture's own aspect ratio.
            guard let upload = ImageTools.pngData(full) else { throw EditError.io("Export konnte nicht gelesen werden.") }
            let result = try await FalClient.briaEdit(image: upload, mask: nil, instruction: p)
            guard let answer = ImageTools.image(from: result) else { throw EditError.io("Ergebnis ist kein Bild.") }
            back = answer
        }
        progress("Gleiche mit dem Original ab …")
        guard let png = ChangeMask.maskedResultPNG(original: full, result: back, width: doc.width, height: doc.height) else {
            throw EditError.io("Ergebnis ist kein Bild.")
        }
        try png.write(to: files.output)

        progress("Füge Ebene ein …")
        let name = layerName(p)
        try insertLayer(from: files.output, into: doc, name: name, maskToSelection: false)
        progress("Fertig: Ebene „\(name)“")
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
