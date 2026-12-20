// AttachmentSupport — pass 4d image attachments: staged composer state,
// thumbnail rendering, and downscale-to-data-URL encoding shared by the
// composer and chat bubbles.

import SwiftUI

/// One attachment staged in the composer, not yet sent. Images carry
/// `dataUrl` (nil while still being downscaled + encoded off-main);
/// documents carry extracted `text`.
struct PendingAttachment: Identifiable, Equatable {
    let id: String
    var kind: String = "image"
    var name: String?
    var dataUrl: String?
    var text: String?
    var thumb: UIImage?
    var isEncoding: Bool

    static func == (lhs: PendingAttachment, rhs: PendingAttachment) -> Bool {
        lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.name == rhs.name
            && lhs.dataUrl == rhs.dataUrl && lhs.isEncoding == rhs.isEncoding
    }
}

/// A persisted attachment rendered on a chat row.
struct ChatAttachment: Equatable {
    let id: String
    let kind: String
    let dataUrl: String
    let name: String?
    let text: String?

    var isImage: Bool { kind == "image" }
}

enum AttachmentCodec {
    /// Longest-edge cap before JPEG encoding; vision endpoints reject
    /// very large frames and base64 balloons quickly past this.
    static let maxEdge: CGFloat = 2048
    static let jpegQuality: CGFloat = 0.85

    /// Decodes, downscales to `maxEdge` (longest side), and encodes as a
    /// `data:image/jpeg;base64,...` URL. Runs off-main; nil when the source
    /// cannot be decoded.
    static func imageDataUrl(from data: Data) -> String? {
        guard let image = UIImage(data: data) else { return nil }
        let scaled = downscale(image)
        guard let jpeg = scaled.jpegData(compressionQuality: jpegQuality) else { return nil }
        return "data:image/jpeg;base64," + jpeg.base64EncodedString()
    }

    static func thumbnail(from data: Data, maxEdge: CGFloat = 112) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        return downscale(image, maxEdge: maxEdge)
    }

    static func downscale(_ image: UIImage, maxEdge: CGFloat = AttachmentCodec.maxEdge) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxEdge, longest > 0 else { return image }
        let scale = maxEdge / longest
        let size = CGSize(
            width: (image.size.width * scale).rounded(.down),
            height: (image.size.height * scale).rounded(.down)
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// Wire format stored in `messages.attachments_json` (pass 4d). Images
    /// carry `dataUrl`, documents carry extracted `text` + `name`.
    static func json(_ attachments: [PendingAttachment]) -> String? {
        let arr: [[String: String]] = attachments.compactMap { pending in
            if let dataUrl = pending.dataUrl, pending.kind == "image" {
                return ["kind": "image", "id": pending.id, "dataUrl": dataUrl]
            }
            if let text = pending.text, pending.kind == "document" {
                var item = ["kind": "document", "id": pending.id, "text": text]
                if let name = pending.name { item["name"] = name }
                return item
            }
            return nil
        }
        guard !arr.isEmpty, let data = try? JSONSerialization.data(withJSONObject: arr)
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func parse(_ json: String?) -> [ChatAttachment] {
        guard let json, let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return arr.compactMap { item in
            let kind = item["kind"] as? String ?? "image"
            let id = item["id"] as? String ?? UUID().uuidString
            if kind == "document" {
                guard let text = item["text"] as? String else { return nil }
                return ChatAttachment(
                    id: id, kind: kind, dataUrl: "",
                    name: item["name"] as? String, text: text
                )
            }
            guard let dataUrl = item["dataUrl"] as? String else { return nil }
            return ChatAttachment(id: id, kind: kind, dataUrl: dataUrl, name: nil, text: nil)
        }
    }
}

// ---------- file processors (pass 4d) ----------

import PDFKit
import AVFoundation

enum FileAttachment {
    /// Text budget for one extracted PDF, so a huge document cannot balloon
    /// the request body.
    static let maxPdfChars = 12_000
    /// Pages rendered as images when a PDF has no text layer (scanned).
    static let maxScannedPages = 4
    static let videoKeyframes = 8

    /// Extracts text from a PDF; `isScanned` marks documents whose pages have
    /// no usable text layer (rendered page images are provided instead).
    static func pdf(
        at url: URL, visionAllowed: Bool
    ) -> (text: String?, isScanned: Bool, pageImages: [Data]) {
        guard let doc = PDFDocument(url: url) else { return (nil, false, []) }
        var text = ""
        for i in 0..<min(doc.pageCount, 40) {
            guard let page = doc.page(at: i), let pageText = page.string, !pageText.isEmpty
            else { continue }
            if !text.isEmpty { text += "\n\n" }
            text += pageText
            if text.count >= maxPdfChars { break }
        }
        if text.count > maxPdfChars {
            text = String(text.prefix(maxPdfChars)) + "\n…(truncated)"
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 40 {
            return (text, false, [])
        }
        guard visionAllowed else { return (nil, true, []) }
        var pages: [Data] = []
        for i in 0..<min(doc.pageCount, maxScannedPages) {
            guard let page = doc.page(at: i),
                  let data = renderPage(page).jpegData(compressionQuality: 0.8)
            else { continue }
            pages.append(data)
        }
        return (nil, pages.isEmpty ? false : true, pages)
    }

    private static func renderPage(_ page: PDFPage) -> UIImage {
        let bounds = page.bounds(for: .mediaBox)
        let longest = max(bounds.width, bounds.height)
        let scale = longest > 0 ? min(1600 / longest, 3) : 2
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            page.draw(with: .mediaBox, to: ctx.cgContext)
        }
    }

    /// Evenly spaced keyframes from a video, as JPEG data (fallback frames
    /// are simply skipped by the generator).
    static func videoKeyframesData(at url: URL) -> [Data] {
        let asset = AVURLAsset(url: url)
        let duration = CMTimeGetSeconds(asset.duration)
        guard duration.isFinite, duration > 0 else { return [] }
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 1600, height: 1600)
        var frames: [Data] = []
        for i in 0..<videoKeyframes {
            let seconds = duration * (Double(i) + 0.5) / Double(videoKeyframes)
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            if let cg = try? gen.copyCGImage(at: time, actualTime: nil) {
                let image = UIImage(cgImage: cg)
                if let data = image.jpegData(compressionQuality: 0.8) {
                    frames.append(data)
                }
            }
        }
        return frames
    }
}

// ---------- pickers (pass 4d) ----------

import PhotosUI
import UniformTypeIdentifiers

/// PHPicker wrapper so the photo library can be opened from a menu item
/// (PhotosPicker cannot be presented programmatically on iOS 16).
struct PhotoLibraryPicker: UIViewControllerRepresentable {
    var onPicked: ([Data]) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 6
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: PhotoLibraryPicker
        init(_ parent: PhotoLibraryPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            let providers = results.map(\.itemProvider)
            parent.dismiss()
            guard !providers.isEmpty else { return }
            var pending: [Data] = []
            let group = DispatchGroup()
            let lock = NSLock()
            for provider in providers {
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    if let data {
                        lock.lock()
                        pending.append(data)
                        lock.unlock()
                    }
                    group.leave()
                }
            }
            group.notify(queue: .main) { [weak self] in
                self?.parent.onPicked(pending)
            }
        }
    }
}

/// Camera capture wrapper (device only; the menu hides it when unavailable).
struct CameraPicker: UIViewControllerRepresentable {
    var onCaptured: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    static var isAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            parent.dismiss()
            if let image = info[.originalImage] as? UIImage,
               let data = image.jpegData(compressionQuality: 0.95) {
                parent.onCaptured(data)
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

/// Decodes a stored data URL into a thumbnail once, off-main; documents
/// render as a file chip with their name.
struct AttachmentThumbView: View {
    let attachment: ChatAttachment
    var side: CGFloat = 64

    @State private var image: UIImage?

    var body: some View {
        Group {
            if attachment.isImage {
                imageThumb
            } else {
                documentChip
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .task {
            guard image == nil, attachment.dataUrl.hasPrefix("data:image/") else { return }
            let encoded = String(attachment.dataUrl.dropFirst("data:image/".count))
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                guard let data = Data(base64Encoded: encoded) else { return nil }
                return UIImage(data: data).map { AttachmentCodec.downscale($0, maxEdge: 256) }
            }.value
            image = decoded
        }
    }

    private var imageThumb: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color(.tertiarySystemFill)
                ProgressView()
            }
        }
    }

    private var documentChip: some View {
        VStack(spacing: 2) {
            Image(systemName: "doc.text.fill")
                .font(.system(size: 18))
                .foregroundStyle(.tint)
            Text(attachment.name ?? "file")
                .font(.system(size: 8))
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 3)
        }
        .frame(width: side, height: side)
        .background(Color(.tertiarySystemFill))
    }
}
