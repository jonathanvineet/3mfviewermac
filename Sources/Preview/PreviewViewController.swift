import Cocoa
import Quartz

@objc(PreviewViewController)
final class PreviewViewController: NSViewController, QLPreviewingController {
    private var viewer: ModelViewerView { view as! ModelViewerView }

    override func loadView() {
        view = ModelViewerView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        preferredContentSize = NSSize(width: 800, height: 600)
    }

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        // Hand the view to Quick Look right away (embedded slicer thumbnail + spinner),
        // then swap in the interactive 3D scene once the mesh is parsed.
        viewer.load(url: url)
        handler(nil)
    }
}
