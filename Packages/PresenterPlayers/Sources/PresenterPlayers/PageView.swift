import AppKit

/// One picture, aspect-fit and centred on black.
final class PageView: NSView {
    private(set) var image: CGImage?
    /// Called when the picture's place in the view changes.
    var onLayout: ((CGRect) -> Void)?
    let rootLayer = CALayer()
    private let imageLayer = CALayer()

    init() {
        super.init(frame: .zero)
        rootLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
        rootLayer.addSublayer(imageLayer)
        // Set before `wantsLayer`: the view hosts our layer and AppKit never draws into it.
        layer = rootLayer
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    /// Where the picture is; the whole view when the slide is black.
    var imageRect: CGRect {
        guard let image, image.width > 0, image.height > 0 else { return bounds }
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let scale = min(bounds.width / width, bounds.height / height)
        let size = CGSize(width: width * scale, height: height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// Nil shows black.
    func show(_ image: CGImage?) {
        self.image = image
        withoutAnimation {
            imageLayer.contents = image
            imageLayer.frame = imageRect
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        withoutAnimation { imageLayer.frame = imageRect }
        onLayout?(imageRect)
    }

    /// A bare `CALayer` cross-fades new contents by default.
    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
