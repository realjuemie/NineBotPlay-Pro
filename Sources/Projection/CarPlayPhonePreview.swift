import SwiftUI
import AVFoundation

/// A one-frame mailbox. The phone reads it at display refresh; BLE reads only
/// when its own transmitter is ready. Neither can backlog the other.
final class CarPlayFrameStore: @unchecked Sendable {
    private let lock = NSLock()
    private var frame: CGImage?

    func publish(_ image: CGImage?) { lock.withLock { frame = image } }
    func latest() -> CGImage? { lock.withLock { frame } }
}

struct CarPlayPhonePreview: UIViewRepresentable {
    let frames: CarPlayFrameStore
    let reservedTop: Int
    var caption: String?
    var onTouch: ((Double, Double, Bool) -> Void)?

    func makeUIView(context: Context) -> VideoView { VideoView() }
    func updateUIView(_ view: VideoView, context: Context) {
        view.frames = frames
        view.reservedTop = reservedTop
        view.caption = caption
        view.setTouchHandler(onTouch)
        view.setNeedsLayout()
    }

    final class VideoView: UIView, UIGestureRecognizerDelegate {
        var frames: CarPlayFrameStore?
        var reservedTop = SmallDisplay.defaultReservedTop
        var caption: String? {
            didSet {
                guard caption != oldValue else { return }
                let rows = caption.map(SmallDisplay.captionRows) ?? []
                captionLabel.text = rows.first
                captionLabel.numberOfLines = rows.count == 2 ? 1 : 2
                nextCaptionLabel.text = rows.dropFirst().first
                nextCaptionLabel.isHidden = rows.count < 2
                accessibilityValue = caption
            }
        }
        private var onTouch: ((Double, Double, Bool) -> Void)?
        private let content = CALayer()
        private let captionBand = UIView()
        private let captionLabel = UILabel()
        private let nextCaptionLabel = UILabel()
        private var displayed: CGImage?
        private var link: CADisplayLink?
        private var contact: CGPoint?
        private lazy var pointer = UILongPressGestureRecognizer(target: self, action: #selector(sendPointer(_:)))

        init() {
            super.init(frame: .zero)
            backgroundColor = .black
            clipsToBounds = true
            content.contentsGravity = .resizeAspect
            content.magnificationFilter = .linear
            layer.addSublayer(content)
            captionBand.isUserInteractionEnabled = false
            captionBand.backgroundColor = .black.withAlphaComponent(0.82)
            addSubview(captionBand)
            captionLabel.textColor = .white
            nextCaptionLabel.textColor = SmallDisplay.nextCaptionColor
            for label in [captionLabel, nextCaptionLabel] {
                label.textAlignment = .center
                label.lineBreakMode = .byTruncatingTail
                captionBand.addSubview(label)
            }
            pointer.minimumPressDuration = 0
            pointer.allowableMovement = .greatestFiniteMagnitude
            pointer.delegate = self
            addGestureRecognizer(pointer)
            isAccessibilityElement = true
            accessibilityLabel = "CarPlay 手机预览"
            accessibilityIdentifier = "carPlayPhonePreview"
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:)") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            link?.invalidate()
            link = nil
            guard window != nil else { release(); return }
            let displayLink = CADisplayLink(target: self, selector: #selector(redraw))
            displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            displayLink.add(to: .main, forMode: .common)
            link = displayLink
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let top = bounds.height * CGFloat(reservedTop) / CGFloat(SmallDisplay.height)
            let scale = bounds.height / CGFloat(SmallDisplay.height)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.frame = CGRect(x: 0, y: top, width: bounds.width, height: bounds.height - top)
            captionBand.isHidden = caption == nil || displayed == nil
            if let displayed, caption != nil {
                let picture = AVMakeRect(aspectRatio: CGSize(width: displayed.width, height: displayed.height), insideRect: content.frame)
                let band = min(picture.height, SmallDisplay.captionHeight * scale)
                captionBand.frame = CGRect(x: picture.minX, y: picture.maxY - band, width: picture.width, height: band)
                let padding = SmallDisplay.captionHorizontalPadding * scale
                let rows = captionBand.bounds.insetBy(dx: padding, dy: 0)
                let (current, next) = rows.divided(atDistance: rows.height / 2, from: .minYEdge)
                captionLabel.frame = nextCaptionLabel.isHidden ? rows : current
                nextCaptionLabel.frame = next
                captionLabel.font = .systemFont(ofSize: max(1, SmallDisplay.captionFontSize * scale), weight: .semibold)
                nextCaptionLabel.font = captionLabel.font
            }
            CATransaction.commit()
        }

        @objc private func redraw() {
            let latest = frames?.latest()
            guard latest !== displayed else { return }
            if latest?.width != displayed?.width || latest?.height != displayed?.height { setNeedsLayout() }
            displayed = latest
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.contents = latest
            CATransaction.commit()
        }

        func setTouchHandler(_ handler: ((Double, Double, Bool) -> Void)?) {
            if handler == nil { release() }
            onTouch = handler
            pointer.isEnabled = handler != nil
            isUserInteractionEnabled = handler != nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            normalized(touch.location(in: self), clamped: false) != nil
        }

        private func normalized(_ point: CGPoint, clamped: Bool) -> CGPoint? {
            guard let displayed else { return nil }
            let frame = AVMakeRect(aspectRatio: CGSize(width: displayed.width, height: displayed.height), insideRect: content.frame)
            guard frame.width > 0, frame.height > 0 else { return nil }
            guard clamped || frame.contains(point) else { return nil }
            return CGPoint(x: min(1, max(0, (point.x - frame.minX) / frame.width)),
                           y: min(1, max(0, (point.y - frame.minY) / frame.height)))
        }

        @objc private func sendPointer(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began, .changed:
                guard let point = normalized(gesture.location(in: self), clamped: true) else { release(); return }
                contact = point
                onTouch?(point.x, point.y, true)
            case .ended:
                if contact != nil, let point = normalized(gesture.location(in: self), clamped: true) {
                    contact = point
                }
                release()
            case .cancelled, .failed: release()
            default: break
            }
        }

        private func release() {
            if let contact { onTouch?(contact.x, contact.y, false) }
            contact = nil
        }
    }
}
