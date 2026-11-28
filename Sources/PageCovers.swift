import SwiftUI
import UIKit
import ImageIO

/// Small pictures of a notebook's first page, for covers. Made in the background once,
/// then kept in memory and in the Caches folder, so scrolling the library never renders PDFs.
enum PageCovers {
    private static let memory: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 300
        return c
    }()
    private static let queue = DispatchQueue(label: "folio.pagecovers", qos: .userInitiated)
    private static let maxSide: CGFloat = 640

    private static var folioRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Folio", isDirectory: true)
    }

    private static var diskDir: URL {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FolioCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func key(_ nb: Notebook) -> String? {
        nb.pages.first.map { nb.id.uuidString + "-" + $0.uuidString }
    }

    /// Already made (memory only, instant).
    static func cached(_ nb: Notebook) -> UIImage? {
        key(nb).flatMap { memory.object(forKey: $0 as NSString) }
    }

    static func image(_ nb: Notebook) async -> UIImage? {
        guard let key = key(nb), let page = nb.pages.first else { return nil }
        if let hit = memory.object(forKey: key as NSString) { return hit }
        let nbId = nb.id
        return await withCheckedContinuation { cont in
            queue.async {
                let file = diskDir.appendingPathComponent(key + "-640.jpg")
                var img = UIImage(contentsOfFile: file.path)
                if img == nil, let made = render(notebookId: nbId, pageId: page) {
                    img = made
                    if let data = made.jpegData(compressionQuality: 0.8) { try? data.write(to: file, options: .atomic) }
                }
                if let img { memory.setObject(img, forKey: key as NSString) }
                cont.resume(returning: img)
            }
        }
    }

    /// The page behind the ink: a PDF page, or an imported picture.
    private static func render(notebookId: UUID, pageId: UUID) -> UIImage? {
        let dir = folioRoot.appendingPathComponent(notebookId.uuidString, isDirectory: true)
        let refURL = dir.appendingPathComponent(pageId.uuidString + ".pdfpage")
        if let data = try? Data(contentsOf: refURL), let ref = try? JSONDecoder().decode(PDFPageRef.self, from: data) {
            let prefix = "bundle:"
            let url: URL
            if ref.file.hasPrefix(prefix), let res = Bundle.main.resourceURL {
                url = res.appendingPathComponent(String(ref.file.dropFirst(prefix.count)))
            } else {
                url = dir.appendingPathComponent(ref.file)
            }
            guard let doc = CGPDFDocument(url as CFURL), doc.isUnlocked else { return nil }
            let bg = PDFBackground(ref: ref, document: doc)
            let s = bg.size
            guard s.width > 0, s.height > 0 else { return nil }
            let k = maxSide / max(s.width, s.height)
            let out = CGSize(width: (s.width * k).rounded(), height: (s.height * k).rounded())
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1
            fmt.opaque = true
            return UIGraphicsImageRenderer(size: out, format: fmt).image { ctx in
                bg.draw(in: CGRect(origin: .zero, size: out), ctx: ctx.cgContext)
            }
        }
        for ext in ["heic", "jpg"] {
            let url = dir.appendingPathComponent(pageId.uuidString + ".bg." + ext)
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { continue }
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                         kCGImageSourceThumbnailMaxPixelSize: maxSide]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) { return UIImage(cgImage: cg) }
        }
        return nil
    }
}

/// The first page, shown on a cover.
struct FirstPageImage: View {
    let notebook: Notebook
    /// Fill the frame (cut off what doesn't fit) instead of fitting inside it.
    var fill = false
    @State private var image: UIImage?

    init(notebook: Notebook, fill: Bool = false) {
        self.notebook = notebook
        self.fill = fill
        _image = State(initialValue: PageCovers.cached(notebook))
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                Color.clear
            }
        }
        .task(id: PageCovers.key(notebook)) {
            let img = await PageCovers.image(notebook)
            if img !== image { image = img }
        }
    }
}
