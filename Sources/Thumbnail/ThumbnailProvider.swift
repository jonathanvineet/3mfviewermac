import Cocoa
import QuickLookThumbnailing

@objc(ThumbnailProvider)
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(for request: QLFileThumbnailRequest, _ handler: @escaping (QLThumbnailReply?, Error?) -> Void) {
        do {
            let archive = try ZipArchive(url: request.fileURL)
            var image: CGImage?
            if let data = ThreeMFDocument.embeddedThumbnailData(in: archive),
               let src = CGImageSourceCreateWithData(data as CFData, nil) {
                image = CGImageSourceCreateImageAtIndex(src, 0, nil)
            }
            if image == nil {
                let doc = try ThreeMFDocument(url: request.fileURL)
                guard doc.totalModelBytes < 150_000_000 else { handler(nil, nil); return }
                let model = try SceneFactory.build(doc)
                let px = CGSize(width: request.maximumSize.width * request.scale,
                                height: request.maximumSize.height * request.scale)
                image = SceneFactory.snapshot(model, size: px)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            }
            guard let img = image else { handler(nil, nil); return }

            let maxS = request.maximumSize
            let aspect = CGFloat(img.width) / CGFloat(max(img.height, 1))
            let size = aspect >= 1 ? CGSize(width: maxS.width, height: maxS.width / aspect)
                                   : CGSize(width: maxS.height * aspect, height: maxS.height)
            handler(QLThumbnailReply(contextSize: size, drawing: { ctx in
                ctx.interpolationQuality = .high
                ctx.draw(img, in: CGRect(origin: .zero, size: size))
                return true
            }), nil)
        } catch {
            handler(nil, error)
        }
    }
}
