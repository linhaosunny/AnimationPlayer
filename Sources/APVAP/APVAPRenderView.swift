import UIKit
import MetalKit
import CoreVideo
import CoreImage
import AVFoundation
import APCore

/// VAP 渲染视图：AVPlayerItemVideoOutput 取解码帧，Core Image/Metal 还原
/// RGB+alpha 双区布局，并按 vapc 声明的遮罩与变换融合图文层。
@MainActor
final class APVAPRenderView: UIView {

    override class var layerClass: AnyClass { CAMetalLayer.self }

    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    private let device: MTLDevice?
    private let ciContext: CIContext?

    private var config: APVAPConfig?
    private var sourcesByID: [String: APVAPConfig.Source] = [:]
    private var fusionImages: [String: CIImage] = [:]
    private var contentModeOverride: UIView.ContentMode = .scaleAspectFit

    private var player: AVPlayer?
    private var output: AVPlayerItemVideoOutput?
    private var displayLink: CADisplayLink?
    private var lastPixelBuffer: CVPixelBuffer?
    private var presentedOnce = false
    private var needsRedrawOnNextTick = false

    /// 首帧成功上屏回调。
    var onFirstFrame: (() -> Void)?
    /// 渲染链路不可恢复错误。
    var onRenderFailure: ((Error) -> Void)?

    init() {
        let device = MTLCreateSystemDefaultDevice()
        self.device = device
        self.ciContext = device.map {
            CIContext(mtlDevice: $0, options: [.cacheIntermediates: false])
        }
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        if let metal = layer as? CAMetalLayer {
            metal.framebufferOnly = false
            metal.isOpaque = false
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been supported") }

    // MARK: - 配置

    func configure(config: APVAPConfig, fusionImages: [String: UIImage], contentMode: UIView.ContentMode) {
        self.config = config
        self.contentModeOverride = contentMode
        self.sourcesByID = Dictionary(uniqueKeysWithValues: config.sources.map { ($0.id, $0) })
        var ciImages: [String: CIImage] = [:]
        for (id, image) in fusionImages {
            if let cgImage = image.cgImage {
                ciImages[id] = CIImage(cgImage: cgImage)
            } else if let ci = CIImage(image: image) {
                ciImages[id] = ci
            }
        }
        self.fusionImages = ciImages
        setNeedsLayout()
    }

    // MARK: - 播放控制

    /// 挂载 AVPlayerItem 并启动渲染时钟；必须在 attach 之后调用 beginPlayback。
    func attach(item: AVPlayerItem, muted: Bool) {
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        item.add(output)
        let player = AVPlayer(playerItem: item)
        player.isMuted = muted
        player.actionAtItemEnd = .pause
        self.player = player
        self.output = output
    }

    func beginPlayback() {
        guard displayLink == nil else {
            player?.play()
            return
        }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        player?.play()
    }

    func pauseRendering() {
        player?.pause()
        displayLink?.isPaused = true
    }

    func resumeRendering() {
        displayLink?.isPaused = false
        player?.play()
    }

    /// 循环播放：回零并继续。
    func seekToZeroAndPlay() {
        guard let player else { return }
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        displayLink?.isPaused = false
        player.play()
    }

    /// 停止并清理：撤销时钟、释放解码资源、清空画面。
    func teardown() {
        displayLink?.invalidate()
        displayLink = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        output = nil
        lastPixelBuffer = nil
        presentedOnce = false
        clearSurface()
    }

    private func clearSurface() {
        guard let ciContext, device != nil,
              let drawable = metalLayer.nextDrawable() else { return }
        let size = metalLayer.drawableSize
        guard size.width > 0, size.height > 0 else { return }
        let clear = CIImage.clear.cropped(to: CGRect(origin: .zero, size: size))
        ciContext.render(clear, to: drawable.texture, commandBuffer: nil,
                         bounds: clear.extent,
                         colorSpace: CGColorSpaceCreateDeviceRGB())
        drawable.present()
    }

    // MARK: - 布局

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = traitCollection.displayScale <= 0 ? 2 : traitCollection.displayScale
        metalLayer.contentsScale = scale
        metalLayer.frame = bounds
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
            needsRedrawOnNextTick = true
        }
    }

    // MARK: - 渲染循环

    @objc private func tick(_ link: CADisplayLink) {
        guard let config, let output, let player else { return }
        guard player.rate > 0 || needsRedrawOnNextTick else { return }
        let itemTime = player.currentTime()
        var buffer: CVPixelBuffer?
        if output.hasNewPixelBuffer(forItemTime: itemTime) {
            buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
            if buffer != nil {
                lastPixelBuffer = buffer
            }
        }
        if buffer == nil {
            guard needsRedrawOnNextTick else { return }
            buffer = lastPixelBuffer
        }
        guard let pixelBuffer = buffer, let composite = composite(pixelBuffer: pixelBuffer, config: config) else { return }
        // 首帧只在真实提交非空 drawable 后发布；提交失败（drawable 暂不可用、
        // 零尺寸等）保留重试标记，由后续 tick 携带新帧或上一帧继续重试上屏。
        // 零尺寸或一直无出图时首帧不会发出，由核心按无首帧终态或超时失败。
        guard present(composite) else {
            needsRedrawOnNextTick = true
            return
        }
        needsRedrawOnNextTick = false
        if !presentedOnce {
            presentedOnce = true
            onFirstFrame?()
        }
    }

    /// 还原 RGB/alpha 并叠加融合层，输出设计坐标系下的合成图。
    private func composite(pixelBuffer: CVPixelBuffer, config: APVAPConfig) -> CIImage? {
        let info = config.info
        let full = CIImage(cvPixelBuffer: pixelBuffer)

        // 1) RGB 区取色，alpha 区灰度拉伸到 RGB 尺寸后作为遮罩，
        //    与官方着色器 rgba = (rgb, alpha.r)（alpha UV 覆盖整个 RGB 面）等价。
        guard let rgb = cropNormalized(full, info.rgbRect, canvas: info.videoSize),
              var alpha = cropNormalized(full, info.alphaRect, canvas: info.videoSize),
              let restore = CIFilter(name: "CIBlendWithMask") else { return nil }
        let alphaExtent = alpha.extent.size
        let rgbExtent = rgb.extent.size
        guard alphaExtent.width > 0, alphaExtent.height > 0 else { return nil }
        alpha = alpha.transformed(by: CGAffineTransform(
            scaleX: rgbExtent.width / alphaExtent.width,
            y: rgbExtent.height / alphaExtent.height
        ))
        restore.setValue(rgb, forKey: kCIInputImageKey)
        restore.setValue(CIImage.clear.cropped(to: rgb.extent), forKey: kCIInputBackgroundImageKey)
        restore.setValue(alpha, forKey: kCIInputMaskImageKey)
        guard var canvas = restore.outputImage else { return nil }

        // 2) 融合层：按 z 升序叠加。
        let frameIndex = Self.frameIndex(at: player?.currentTime() ?? .zero, info: info)
        for object in config.objects(atFrame: frameIndex) {
            guard object.renderRect.width > 0.5, object.renderRect.height > 0.5,
                  let layerImage = fusionImages[object.sourceID] else { continue }
            var layer = fitted(layerImage, source: sourcesByID[object.sourceID], renderSize: object.renderRect.size)
            if let maskRect = object.maskRect,
               let mask = cropNormalized(full, maskRect, canvas: info.videoSize) {
                layer = masked(layer, mask: mask, rotationDegrees: object.maskRotation)
            }
            // 设计稿为左上原点，复合空间为 CI 左下原点：翻转 Y 后排版。
            let positioned = layer.transformed(by: CGAffineTransform(
                translationX: object.renderRect.minX,
                y: info.designSize.height - object.renderRect.maxY
            ))
            canvas = positioned.composited(over: canvas)
        }
        return canvas
    }

    /// 由播放时间推当前融合帧序号。无效 CMTime（seconds 为 NaN）或异常时间戳
    /// 超出 Int 表示范围时直接 Int() 会 trap，统一走安全转换并钳位到 [0, framesCount-1]。
    /// 末帧上界同样先钳位再减 1：绕过解析直接构造的 Info 可能带负 framesCount
    /// （含 Int.min），先减后钳会整数下溢 trap。
    nonisolated static func frameIndex(at time: CMTime, info: APVAPConfig.Info) -> Int {
        let last = max(info.framesCount, 1) - 1
        let product = time.seconds * Double(info.fps)
        guard let raw = Int(exactly: product.rounded()) else {
            return product > 0 ? last : 0
        }
        return min(max(raw, 0), last)
    }

    /// 裁出视频帧坐标（素材 JSON 为左上原点，CI 为左下原点）中的矩形并平移到原点。
    private func cropNormalized(_ image: CIImage, _ rect: CGRect, canvas: CGSize) -> CIImage? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        let ciRect = CGRect(
            x: rect.minX,
            y: canvas.height - rect.maxY,
            width: rect.width,
            height: rect.height
        )
        let cropped = image.cropped(to: ciRect)
        guard !cropped.extent.isEmpty else { return nil }
        return cropped.transformed(by: CGAffineTransform(translationX: -ciRect.minX, y: -ciRect.minY))
    }

    /// 按素材 fitType 把融合源图适配到渲染矩形。
    private func fitted(_ image: CIImage, source: APVAPConfig.Source?, renderSize: CGSize) -> CIImage {
        let extent = image.extent.size
        guard extent.width > 0, extent.height > 0 else { return image }
        let scaled: CIImage
        if source?.fit == .centerFull {
            let s = max(renderSize.width / extent.width, renderSize.height / extent.height)
            let full = image.transformed(by: CGAffineTransform(scaleX: s, y: s))
            let overX = (full.extent.width - renderSize.width) / 2
            let overY = (full.extent.height - renderSize.height) / 2
            scaled = full.cropped(to: CGRect(x: overX, y: overY, width: renderSize.width, height: renderSize.height))
        } else {
            // fitXY：直接拉伸到渲染矩形。
            scaled = image.transformed(by: CGAffineTransform(
                scaleX: renderSize.width / extent.width,
                y: renderSize.height / extent.height
            ))
        }
        return scaled
    }

    /// 用视频内遮罩（白=可见）裁剪融合层，等价官方 source.a * mask.r。
    private func masked(_ layer: CIImage, mask: CIImage, rotationDegrees: Int) -> CIImage {
        var m = mask
        if rotationDegrees != 0 {
            // 官方 mt 语义：遮罩采样坐标旋转，等价于遮罩图绕中心旋转后仍取原窗口。
            let angle = -CGFloat(rotationDegrees) * .pi / 180
            let center = CGPoint(x: m.extent.midX, y: m.extent.midY)
            let window = m.extent
            m = m.transformed(by: CGAffineTransform(translationX: -center.x, y: -center.y)
                .rotated(by: angle)
                .translatedBy(x: center.x, y: center.y))
            m = m.cropped(to: CGRect(
                x: center.x - window.width / 2,
                y: center.y - window.height / 2,
                width: window.width,
                height: window.height
            ))
        }
        let target = layer.extent.size
        guard m.extent.width > 0, m.extent.height > 0 else { return layer }
        let scaledMask = m.transformed(by: CGAffineTransform(
            scaleX: target.width / m.extent.width,
            y: target.height / m.extent.height
        ))
        guard let filter = CIFilter(name: "CIBlendWithMask") else { return layer }
        filter.setValue(layer, forKey: kCIInputImageKey)
        filter.setValue(CIImage.clear.cropped(to: layer.extent), forKey: kCIInputBackgroundImageKey)
        filter.setValue(scaledMask, forKey: kCIInputMaskImageKey)
        return filter.outputImage ?? layer
    }

    /// 将设计坐标系的合成图按 contentMode 映射到 drawable 并上屏。
    /// - Returns: 是否真实提交了非空 drawable；false 表示 drawable 暂不可用、
    ///   目标尺寸或合成图为空，画面未上屏，调用方应在后续帧重试。
    private func present(_ composite: CIImage) -> Bool {
        guard let ciContext, device != nil,
              let drawable = metalLayer.nextDrawable() else { return false }
        let target = metalLayer.drawableSize
        guard target.width > 0, target.height > 0 else { return false }
        let source = composite.extent.size
        guard source.width > 0, source.height > 0 else { return false }

        var scale: CGFloat
        switch contentModeOverride {
        case .scaleAspectFill: scale = max(target.width / source.width, target.height / source.height)
        case .center, .redraw, .top, .bottom, .left, .right, .topLeft, .topRight, .bottomLeft, .bottomRight:
            scale = 1
        default: scale = min(target.width / source.width, target.height / source.height)
        }
        let scaledSize = CGSize(width: source.width * scale, height: source.height * scale)
        let origin = CGPoint(x: (target.width - scaledSize.width) / 2, y: (target.height - scaledSize.height) / 2)
        let transform = CGAffineTransform(translationX: origin.x, y: origin.y)
            .scaledBy(x: scale, y: scale)
        let placed = composite.transformed(by: transform)
        let background = CIImage.clear.cropped(to: CGRect(origin: .zero, size: target))
        let final = placed.composited(over: background)
        ciContext.render(final, to: drawable.texture, commandBuffer: nil,
                         bounds: CGRect(origin: .zero, size: target),
                         colorSpace: CGColorSpaceCreateDeviceRGB())
        drawable.present()
        return true
    }
}
