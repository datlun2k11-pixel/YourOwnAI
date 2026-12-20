// AttachmentSupport — pass 4d image attachments: staged composer state,
// thumbnail rendering, and downscale-to-data-URL encoding shared by the
// composer and chat bubbles.

import SwiftUI

/// One attachment staged in the composer, not yet sent. `dataUrl` is nil
/// while the image is still being downscaled + encoded off-main.
struct PendingAttachment: Identifiable, Equatable {
    let id: String
    var dataUrl: String?
    var thumb: UIImage?
    var isEncoding: Bool

    static func == (lhs: PendingAttachment, rhs: PendingAttachment) -> Bool {
        lhs.id == rhs.id && lhs.dataUrl == rhs.dataUrl && lhs.isEncoding == rhs.isEncoding
    }
}

/// A persisted attachment rendered on a chat row.
struct ChatAttachment: Equatable {
    let id: String
    let dataUrl: String

    var isImage: Bool { dataUrl.hasPrefix("data:image/") }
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

    /// Wire format stored in `messages.attachments_json` (pass 4d).
    static func json(_ attachments: [(id: String, dataUrl: String)]) -> String? {
        let arr = attachments.map { ["kind": "image", "dataUrl": $0.dataUrl] }
        guard let data = try? JSONSerialization.data(withJSONObject: arr) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func parse(_ json: String?) -> [ChatAttachment] {
        guard let json, let data = json.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return arr.compactMap { item in
            guard let dataUrl = item["dataUrl"] as? String else { return nil }
            let id = item["id"] as? String ?? UUID().uuidString
            return ChatAttachment(id: id, dataUrl: dataUrl)
        }
    }
}

/// Decodes a stored data URL into a thumbnail once, off-main.
struct AttachmentThumbView: View {
    let dataUrl: String
    var side: CGFloat = 64

    @State private var image: UIImage?

    var body: some View {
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
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .task {
            guard image == nil, dataUrl.hasPrefix("data:image/") else { return }
            let encoded = String(dataUrl.dropFirst("data:image/".count))
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                guard let data = Data(base64Encoded: encoded) else { return nil }
                return UIImage(data: data).map { AttachmentCodec.downscale($0, maxEdge: 256) }
            }.value
            image = decoded
        }
    }
}
