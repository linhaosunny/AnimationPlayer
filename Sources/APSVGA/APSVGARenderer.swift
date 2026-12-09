import APCore
import AVFoundation
import QuartzCore
import UIKit

/// Hosts the movie's layer tree and maps the requested UIView content mode onto it.
@MainActor
final class APSVGARendererView: UIView {
    var movieSize: CGSize = .zero
    let drawLayer = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.addSublayer(drawLayer)
        drawLayer.masksToBounds = true
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyScaling()
    }

    /// Scales the video box into the view following UIView content-mode conventions.
    func applyScaling() {
        guard movieSize.width > 0, movieSize.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        let scaleX = bounds.width / movieSize.width
        let scaleY = bounds.height / movieSize.height
        let scale: CGFloat
        switch contentMode {
        case .scaleAspectFill: scale = max(scaleX, scaleY)
        case .center: scale = 1
        case .scaleToFill: scale = 1 // non-uniform below
        case .redraw, .top, .bottom, .left, .right, .topLeft, .topRight, .bottomLeft, .bottomRight:
            scale = min(scaleX, scaleY) // anchor-edge modes degrade to fit; still centered
        default: scale = min(scaleX, scaleY)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drawLayer.bounds = CGRect(origin: .zero, size: movieSize)
        drawLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        if contentMode == .scaleToFill {
            drawLayer.transform = CATransform3DMakeScale(scaleX, scaleY, 1)
        } else {
            drawLayer.transform = CATransform3DMakeScale(scale, scale, 1)
        }
        CATransaction.commit()
    }
}

/// One sprite's presentation: bitmap + vector sublayers, stepped frame by frame.
@MainActor
private final class APSVGAContentLayer: CALayer {
    private let sprite: APSVGASprite
    let bitmapLayer = CALayer()
    let vectorLayer = CALayer()
    private let bitmap: CGImage?
    private let keepSource: [Int]
    private var drawnSource = -1
    private var lastClipPath: String?

    init(sprite: APSVGASprite, bitmap: CGImage?) {
        self.sprite = sprite
        self.bitmap = bitmap
        var keepSource = [Int](repeating: 0, count: max(sprite.frames.count, 1))
        var lastNonKeep = 0
        for (index, frame) in sprite.frames.enumerated() {
            if frame.isKeepFrame {
                keepSource[index] = lastNonKeep
            } else {
                lastNonKeep = index
            }
        }
        self.keepSource = keepSource
        super.init()
        backgroundColor = UIColor.clear.cgColor
        masksToBounds = false
        if let bitmap {
            bitmapLayer.contents = bitmap
        }
        bitmapLayer.contentsGravity = .resize
        addSublayer(bitmapLayer)
        addSublayer(vectorLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func step(to index: Int) {
        guard !sprite.frames.isEmpty else {
            isHidden = true
            return
        }
        let clamped = min(max(index, 0), sprite.frames.count - 1)
        let item = sprite.frames[clamped]
        guard item.alpha > 0.01 else {
            isHidden = true
            return
        }
        isHidden = false
        opacity = Float(item.alpha)

        // Position like the reference engine: lay out at the frame rect, apply the frame
        // transform, then shift so the transformed bounding box lands on the layout origin.
        let minimum = item.transformedMinimum
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        position = .zero
        transform = CATransform3DIdentity
        frame = item.layout.rect
        transform = CATransform3DMakeAffineTransform(item.transform.affine)
        let offsetX = frame.origin.x - minimum.x
        let offsetY = frame.origin.y - minimum.y
        position = CGPoint(x: position.x - offsetX, y: position.y - offsetY)
        bitmapLayer.frame = bounds
        vectorLayer.frame = bounds

        if let clipPath = item.clipPath, !clipPath.isEmpty {
            if clipPath != lastClipPath {
                lastClipPath = clipPath
                let mask = CAShapeLayer()
                mask.path = APSVGAPath.parse(clipPath)
                mask.fillColor = UIColor.black.cgColor
                mask.frame = bounds
                self.mask = mask
            } else if let mask = self.mask as? CAShapeLayer {
                mask.frame = bounds
            }
        } else {
            mask = nil
            lastClipPath = nil
        }
        CATransaction.commit()

        drawVectorShapes(at: clamped)
    }

    /// Rebuilds vector sublayers only when the effective source frame changes;
    /// "keep" frames reuse the most recent real shape set.
    private func drawVectorShapes(at frame: Int) {
        let source = sprite.frames[frame].isKeepFrame ? keepSource[frame] : frame
        guard source != drawnSource else { return }
        drawnSource = source
        vectorLayer.sublayers = nil
        let shapes = sprite.frames[source].shapes
        guard !shapes.isEmpty else { return }

        var layers: [CALayer] = []
        layers.reserveCapacity(shapes.count)
        for shape in shapes {
            guard let layer = makeShapeLayer(for: shape) else { continue }
            layers.append(layer)
        }
        vectorLayer.sublayers = layers
    }

    private func makeShapeLayer(for shape: APSVGAShape) -> CAShapeLayer? {
        let path: CGPath
        switch shape.geometry {
        case .keep:
            return nil
        case .path(let data):
            guard !data.isEmpty else { return nil }
            path = APSVGAPath.parse(data)
        case .rect(let x, let y, let width, let height, let cornerRadius):
            path = CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
                          cornerWidth: max(0, cornerRadius), cornerHeight: max(0, cornerRadius), transform: nil)
        case .ellipse(let x, let y, let radiusX, let radiusY):
            path = CGPath(ellipseIn: CGRect(x: x - radiusX, y: y - radiusY, width: radiusX * 2, height: radiusY * 2), transform: nil)
        }

        let layer = CAShapeLayer()
        layer.path = path
        layer.backgroundColor = UIColor.clear.cgColor
        layer.fillColor = shape.fill.map { UIColor(red: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha).cgColor }
            ?? UIColor.clear.cgColor
        if let stroke = shape.stroke {
            layer.strokeColor = UIColor(red: stroke.red, green: stroke.green, blue: stroke.blue, alpha: stroke.alpha).cgColor
            layer.lineWidth = shape.strokeWidth
            switch shape.lineCap {
            case .round: layer.lineCap = .round
            case .square: layer.lineCap = .square
            case .butt: layer.lineCap = .butt
            }
            switch shape.lineJoin {
            case .round: layer.lineJoin = .round
            case .bevel: layer.lineJoin = .bevel
            case .miter: layer.lineJoin = .miter
            }
            layer.miterLimit = shape.miterLimit
            layer.lineDashPhase = shape.lineDashIII
            if shape.lineDashI > 0 || shape.lineDashII > 0 {
                layer.lineDashPattern = [NSNumber(value: Double(max(1, shape.lineDashI))),
                                     NSNumber(value: Double(max(0.1, shape.lineDashII)))]
            }
        }
        if let transform = shape.transform {
            layer.transform = CATransform3DMakeAffineTransform(transform.affine)
        }
        return layer
    }
}

/// Drives a parsed document on the shared display clock: real frame stepping, matte
/// composition, pause/resume with elapsed-time accounting, and full clock teardown on stop.
@MainActor
final class APSVGARenderer: NSObject, APRenderer {
    private let hostView: APSVGARendererView
    var view: UIView { hostView }

    /// Typed accessor for verification code that needs the draw layer directly.
    var svgaView: APSVGARendererView { hostView }
    private let document: APSVGADocument
    private let repeatMode: APRepeat
    private let replacements: [String: CGImage]
    private var contentLayers: [APSVGAContentLayer] = []
    private var audioPlayers: [(player: AVAudioPlayer, audio: APSVGAAudio)] = []

    private var events: (@MainActor (APRendererEvent) -> Void)?
    private var clockID: UUID?
    private var elapsed: TimeInterval = 0
    private var runningSince: CFTimeInterval?
    private var lastFrame = -1
    private var finishedReported = false

    init(document: APSVGADocument, request: APPlaybackRequest, replacements: [String: CGImage]) {
        self.document = document
        self.repeatMode = request.repeatMode
        self.replacements = replacements
        let view = APSVGARendererView(frame: .zero)
        view.movieSize = document.size
        view.contentMode = request.contentMode
        self.hostView = view
        super.init()
        buildLayerTree()
        if !request.isMuted {
            prepareAudio()
        }
    }

    private func buildLayerTree() {
        hostView.drawLayer.sublayers = nil
        contentLayers = []
        var matteHosts: [String: CALayer] = [:]

        for sprite in document.sprites {
            var bitmap: CGImage?
            if let imageKey = sprite.imageKey {
                let key = (imageKey as NSString).deletingPathExtension
                bitmap = replacements[key] ?? document.images[key]
            }
            let content = APSVGAContentLayer(sprite: sprite, bitmap: bitmap)
            contentLayers.append(content)

            if let imageKey = sprite.imageKey, imageKey.hasSuffix(".matte") {
                // Matte sprites never draw themselves; they become the alpha mask of a host
                // layer that following matte-keyed siblings render into.
                let host = CALayer()
                host.mask = content
                matteHosts[imageKey] = host
            } else if let matteKey = sprite.matteKey, let host = matteHosts[matteKey] {
                if host.superlayer == nil {
                    hostView.drawLayer.addSublayer(host)
                }
                host.addSublayer(content)
            } else {
                hostView.drawLayer.addSublayer(content)
            }
        }
    }

    private func prepareAudio() {
        for audio in document.audios {
            guard let data = document.audioData[audio.audioKey] else { continue }
            guard let player = try? AVAudioPlayer(data: data) else { continue }
            player.prepareToPlay()
            audioPlayers.append((player, audio))
        }
    }

    // MARK: - APRenderer

    func start(events: @escaping @MainActor (APRendererEvent) -> Void) {
        self.events = events
        step(to: 0)
        events(.firstFrame)
        resume()
    }

    func pause() {
        if let since = runningSince { elapsed += max(0, CACurrentMediaTime() - since) }
        runningSince = nil
        if let clockID {
            APDisplayClock.shared.unsubscribe(clockID)
            self.clockID = nil
        }
        for entry in audioPlayers where entry.player.isPlaying {
            entry.player.pause()
        }
    }

    func resume() {
        guard clockID == nil, events != nil, !finishedReported else { return }
        runningSince = CACurrentMediaTime()
        clockID = APDisplayClock.shared.subscribe { [weak self] in self?.advance(at: $0) }
    }

    func stop() {
        pause()
        events = nil
        contentLayers = []
        hostView.drawLayer.sublayers = nil
        for entry in audioPlayers {
            entry.player.stop()
        }
        audioPlayers = []
    }

    // MARK: - Frame stepping

    /// Display-clock entry point; internal so verification tests can drive exact timestamps.
    func advance(at timestamp: CFTimeInterval) {
        guard let since = runningSince else { return }
        let position = elapsed + max(0, timestamp - since)
        let duration = document.duration

        if case .count(let count) = repeatMode, duration > 0, position >= Double(count) * duration {
            finish()
            return
        }

        let local = duration > 0 ? position.truncatingRemainder(dividingBy: duration) : 0
        let frame = min(document.frames - 1, max(0, Int(local * Double(document.fps))))
        if frame != lastFrame {
            step(to: frame)
        }
    }

    private func finish() {
        guard !finishedReported else { return }
        finishedReported = true
        step(to: document.frames - 1)
        let completion = events
        stop()
        completion?(.finished)
    }

    private func step(to frame: Int) {
        lastFrame = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in contentLayers {
            layer.step(to: frame)
        }
        CATransaction.commit()
        updateAudio(for: frame)
    }

    private func updateAudio(for frame: Int) {
        guard !audioPlayers.isEmpty, runningSince != nil else { return }
        for entry in audioPlayers {
            let active = entry.audio.startFrame <= frame && frame <= entry.audio.endFrame
            if active, !entry.player.isPlaying {
                entry.player.currentTime = TimeInterval(entry.audio.startTime) / 1000
                entry.player.play()
            } else if !active, entry.player.isPlaying {
                entry.player.stop()
            }
        }
    }
}
