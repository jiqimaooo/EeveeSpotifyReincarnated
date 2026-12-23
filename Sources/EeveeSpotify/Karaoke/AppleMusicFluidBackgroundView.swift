import MetalKit
import UIKit

private struct FluidComposeParamsMirror {
    var time: Float
    var crossfade: Float
    var aspectRatio: Float
    var saturation: Float
    var maxLuminance: Float
    var padding0: Float = 0
    var padding1: Float = 0
    var padding2: Float = 0
}

private struct KawaseParamsMirror {
    var texelSize: SIMD2<Float>
    var offset: Float
    var padding: Float = 0
}

private struct PresentParamsMirror {
    var time: Float
    var vignetteStrength: Float
    var dimAmount: Float
    var padding: Float = 0
}

/// Multi-pass Apple Music-style fluid album art Metal background.
///
/// Pipeline:
///   1. Crossfade & 4-layer radially twisted rotating artwork compose -> 256x256
///   2. Two-stage Kawase downsample -> 128x128 -> 64x64
///   3. Kawase tent upsample -> 128x128
///   4. Fullscreen present with vignette & triangular dithering
///
/// Compiles from an embedded MSL string fallback when an older on-disk .metallib lacks
/// the multi-pass entry points (important for dylib-only hot-reload deployments).
final class AppleMusicFluidBackgroundView: UIView {
    private static var cachedLibraryLock = NSLock()
    private static var cachedLibrary: MTLLibrary?

    private var mtkView: MTKView?
    private var renderer: Renderer?
    private let fallbackGradientLayer = CAGradientLayer()
    private var glassOverlay: UIVisualEffectView?

    private var isVisible = false
    private var isInForeground = UIApplication.shared.applicationState == .active
    private var backgroundStyle: KaraokeBackgroundStyle = .fluidArtwork
    private var pendingInitialArtwork: UIImage?
    private var pendingTransitionArtwork: UIImage?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.06, green: 0.06, blue: 0.09, alpha: 1.0)
        setupFallbackGradient()
        setupMetalIfSupported()
        observeAppLifecycle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fallbackGradientLayer.frame = bounds
        mtkView?.frame = bounds
        glassOverlay?.frame = bounds
    }

    func setBackgroundStyle(_ style: KaraokeBackgroundStyle) {
        backgroundStyle = style
        switch style {
        case .fluidArtwork:
            glassOverlay?.removeFromSuperview()
            glassOverlay = nil
            mtkView?.isHidden = false
            fallbackGradientLayer.isHidden = (mtkView != nil)
            backgroundColor = UIColor(red: 0.06, green: 0.06, blue: 0.09, alpha: 1.0)
            updateRenderPauseState()
        case .darkGlass:
            mtkView?.isHidden = true
            mtkView?.isPaused = true
            fallbackGradientLayer.isHidden = true
            backgroundColor = .clear
            installGlassBackdropIfNeeded()
        }
    }

    func setInitialArtwork(_ image: UIImage, dominantColors: [UIColor]) {
        updateFallbackGradientColors(dominantColors)
        if isInForeground {
            pendingInitialArtwork = nil
            pendingTransitionArtwork = nil
            renderer?.setInitialArtworkSynchronously(image)
        } else {
            pendingInitialArtwork = image
            pendingTransitionArtwork = nil
        }
        if let tint = dominantColors.first ?? AlbumColor.current,
           #available(iOS 26.0, *),
           let glassOverlay {
            let effect = UIGlassEffect(style: .regular)
            effect.tintColor = tint.withAlphaComponent(0.28)
            glassOverlay.effect = effect
        }
    }

    func updateArtwork(_ image: UIImage?, dominantColors: [UIColor]) {
        updateFallbackGradientColors(dominantColors)
        if let image {
            if isInForeground {
                pendingTransitionArtwork = nil
                renderer?.transition(to: image)
            } else {
                pendingTransitionArtwork = image
            }
        }
        if let tint = dominantColors.first ?? AlbumColor.current,
           #available(iOS 26.0, *),
           let glassOverlay {
            let effect = UIGlassEffect(style: .regular)
            effect.tintColor = tint.withAlphaComponent(0.28)
            glassOverlay.effect = effect
        }
    }

    func setPlaying(_ playing: Bool) {
        renderer?.setPlaying(playing)
    }

    func setDimmed(_ dimmed: Bool) {
        renderer?.setDimAmount(dimmed ? 0.14 : 0.0)
    }

    func setDimAmount(_ amount: Float) {
        renderer?.setDimAmount(amount)
    }

    func setActive(_ active: Bool) {
        isVisible = active
        updateRenderPauseState()
    }

    private func setupFallbackGradient() {
        fallbackGradientLayer.colors = [
            UIColor(red: 0.16, green: 0.12, blue: 0.28, alpha: 1).cgColor,
            UIColor(red: 0.07, green: 0.08, blue: 0.16, alpha: 1).cgColor,
            UIColor(red: 0.04, green: 0.04, blue: 0.08, alpha: 1).cgColor,
        ]
        fallbackGradientLayer.startPoint = CGPoint(x: 0.15, y: 0.0)
        fallbackGradientLayer.endPoint = CGPoint(x: 0.85, y: 1.0)
        layer.addSublayer(fallbackGradientLayer)
    }

    private func updateFallbackGradientColors(_ colors: [UIColor]) {
        let resolved: [CGColor]
        if colors.count >= 3 {
            resolved = colors.prefix(3).map { darkenedForLegibility($0).cgColor }
        } else if let first = colors.first {
            let base = darkenedForLegibility(first)
            resolved = [base.cgColor, base.withAlphaComponent(0.75).cgColor, UIColor(red: 0.05, green: 0.05, blue: 0.08, alpha: 1).cgColor]
        } else {
            return
        }
        let anim = CABasicAnimation(keyPath: "colors")
        anim.duration = 0.75
        anim.fromValue = fallbackGradientLayer.presentation()?.colors ?? fallbackGradientLayer.colors
        anim.toValue = resolved
        fallbackGradientLayer.colors = resolved
        fallbackGradientLayer.add(anim, forKey: "colors")
    }

    private func darkenedForLegibility(_ color: UIColor) -> UIColor {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if color.getHue(&h, saturation: &s, brightness: &b, alpha: &a) {
            return UIColor(hue: h, saturation: min(1.0, s * 1.15), brightness: min(0.42, max(0.14, b * 0.72)), alpha: 1.0)
        }
        return color
    }

    private func setupMetalIfSupported() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let renderer = Renderer(device: device) else {
            return
        }
        let view = MTKView(frame: bounds, device: device)
        view.preferredFramesPerSecond = 30
        view.enableSetNeedsDisplay = false
        view.isPaused = true
        view.framebufferOnly = true
        view.clearColor = MTLClearColor(red: 0.05, green: 0.05, blue: 0.08, alpha: 1.0)
        view.delegate = renderer
        view.isUserInteractionEnabled = false
        addSubview(view)

        self.mtkView = view
        self.renderer = renderer
        renderer.setAllowsGPUWork(isInForeground)
        fallbackGradientLayer.isHidden = false
    }

    private func installGlassBackdropIfNeeded() {
        guard glassOverlay == nil else { return }
        let view = UIVisualEffectView(effect: nil)
        view.frame = bounds
        view.overrideUserInterfaceStyle = .dark
        view.isUserInteractionEnabled = false
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect(style: .regular)
            effect.tintColor = AlbumColor.current?.withAlphaComponent(0.28)
            view.effect = effect
        } else {
            view.effect = UIBlurEffect(style: .systemUltraThinMaterialDark)
        }
        addSubview(view)
        glassOverlay = view
    }

    private func observeAppLifecycle() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillResignActive),
            name: UIApplication.willResignActiveNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillResignActive),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc private func handleWillResignActive() {
        isInForeground = false
        renderer?.setAllowsGPUWork(false)
        updateRenderPauseState()
    }

    @objc private func handleDidBecomeActive() {
        isInForeground = true
        renderer?.setAllowsGPUWork(true)
        if let initial = pendingInitialArtwork {
            pendingInitialArtwork = nil
            renderer?.setInitialArtworkSynchronously(initial)
        }
        if let transition = pendingTransitionArtwork {
            pendingTransitionArtwork = nil
            renderer?.transition(to: transition)
        }
        updateRenderPauseState()
    }

    private func updateRenderPauseState() {
        let shouldRun = isVisible && isInForeground && backgroundStyle == .fluidArtwork
        mtkView?.isPaused = !shouldRun
        if shouldRun, let mtkView, mtkView.bounds.width > 1, mtkView.bounds.height > 1 {
            mtkView.draw()
        }
    }

    // MARK: - Metal Renderer

    private final class Renderer: NSObject, MTKViewDelegate {
        private let device: MTLDevice
        private let commandQueue: MTLCommandQueue
        private let composePipeline: MTLRenderPipelineState
        private let downPipeline: MTLRenderPipelineState
        private let upPipeline: MTLRenderPipelineState
        private let presentPipeline: MTLRenderPipelineState

        private let tex256: MTLTexture
        private let tex128: MTLTexture
        private let tex64: MTLTexture
        private let fallbackTexture: MTLTexture

        private var previousTexture: MTLTexture
        private var currentTexture: MTLTexture
        private var crossfadeProgress: Float = 1.0
        private var hasRealArtwork = false

        private var fluidTime: Float = Float.random(in: 0..<60)
        private var lastFrameTimestamp: CFTimeInterval = 0
        private var targetSpeed: Float = 1.0
        private var currentSpeed: Float = 1.0
        private var targetDim: Float = 0.0
        private var currentDim: Float = 0.0

        private let stateLock = NSLock()
        private var allowsGPUWork = true
        private let textureQueue = DispatchQueue(label: "com.eevee.karaoke.metal.texture", qos: .userInitiated)

        init?(device: MTLDevice) {
            self.device = device
            guard let queue = device.makeCommandQueue() else { return nil }
            self.commandQueue = queue

            guard let library = Self.resolveShaderLibrary(device: device),
                  let vertexFn = library.makeFunction(name: "karaoke_bg_vertex"),
                  let composeFn = library.makeFunction(name: "am_fluid_compose_fragment"),
                  let downFn = library.makeFunction(name: "am_kawase_down_fragment"),
                  let upFn = library.makeFunction(name: "am_kawase_up_fragment"),
                  let presentFn = library.makeFunction(name: "am_present_fragment") else {
                writeDebugLog("[Karaoke] Failed to resolve Apple Music fluid Metal shader functions")
                return nil
            }

            func makePipeline(_ fragment: MTLFunction, pixelFormat: MTLPixelFormat) -> MTLRenderPipelineState? {
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = vertexFn
                desc.fragmentFunction = fragment
                desc.colorAttachments[0].pixelFormat = pixelFormat
                return try? device.makeRenderPipelineState(descriptor: desc)
            }

            guard let composePipeline = makePipeline(composeFn, pixelFormat: .bgra8Unorm),
                  let downPipeline = makePipeline(downFn, pixelFormat: .bgra8Unorm),
                  let upPipeline = makePipeline(upFn, pixelFormat: .bgra8Unorm),
                  let presentPipeline = makePipeline(presentFn, pixelFormat: .bgra8Unorm),
                  let tex256 = Self.makeOffscreenTexture(device: device, width: 256, height: 256),
                  let tex128 = Self.makeOffscreenTexture(device: device, width: 128, height: 128),
                  let tex64 = Self.makeOffscreenTexture(device: device, width: 64, height: 64),
                  let fallback = Self.makeDefaultAmbientTexture(device: device) else {
                return nil
            }

            self.composePipeline = composePipeline
            self.downPipeline = downPipeline
            self.upPipeline = upPipeline
            self.presentPipeline = presentPipeline
            self.tex256 = tex256
            self.tex128 = tex128
            self.tex64 = tex64
            self.fallbackTexture = fallback
            self.previousTexture = fallback
            self.currentTexture = fallback
            super.init()
        }

        func setAllowsGPUWork(_ allowed: Bool) {
            stateLock.lock()
            allowsGPUWork = allowed
            stateLock.unlock()
            if !allowed {
                // Drain any in-flight off-main texture upload before iOS suspends GPU execution.
                textureQueue.sync {}
            }
        }

        private func isGPUWorkAllowed() -> Bool {
            stateLock.lock()
            let allowed = allowsGPUWork
            stateLock.unlock()
            return allowed
        }

        func setPlaying(_ playing: Bool) {
            stateLock.lock()
            targetSpeed = playing ? 1.0 : 0.08
            stateLock.unlock()
        }

        func setDimAmount(_ amount: Float) {
            stateLock.lock()
            targetDim = max(0.0, min(0.45, amount))
            stateLock.unlock()
        }

        func setInitialArtworkSynchronously(_ image: UIImage) {
            guard isGPUWorkAllowed() else { return }
            guard let cgImage = Self.resizedCGImage(image, maxDimension: 256) else { return }
            let loader = MTKTextureLoader(device: device)
            guard let texture = try? loader.newTexture(cgImage: cgImage, options: [
                .SRGB: false,
                .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
            ]) else { return }
            stateLock.lock()
            previousTexture = texture
            currentTexture = texture
            crossfadeProgress = 1.0
            hasRealArtwork = true
            stateLock.unlock()
        }

        func transition(to image: UIImage) {
            guard isGPUWorkAllowed() else { return }
            guard let cgImage = Self.resizedCGImage(image, maxDimension: 256) else { return }
            textureQueue.async { [weak self] in
                guard let self, self.isGPUWorkAllowed() else { return }
                let loader = MTKTextureLoader(device: self.device)
                guard let texture = try? loader.newTexture(cgImage: cgImage, options: [
                    .SRGB: false,
                    .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
                ]) else { return }

                self.stateLock.lock()
                if self.hasRealArtwork {
                    self.previousTexture = self.currentTexture
                    self.currentTexture = texture
                    self.crossfadeProgress = 0.0
                } else {
                    self.previousTexture = self.fallbackTexture
                    self.currentTexture = texture
                    self.crossfadeProgress = 0.0
                    self.hasRealArtwork = true
                }
                self.stateLock.unlock()
            }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard isGPUWorkAllowed() else { return }
            guard let drawable = view.currentDrawable,
                  let presentPassDesc = view.currentRenderPassDescriptor,
                  let commandBuffer = commandQueue.makeCommandBuffer() else {
                return
            }

            let now = CACurrentMediaTime()
            let dt: Float = lastFrameTimestamp == 0 ? (1.0 / 30.0) : min(0.1, Float(max(0, now - lastFrameTimestamp)))
            lastFrameTimestamp = now

            stateLock.lock()
            currentSpeed += (targetSpeed - currentSpeed) * min(1.0, dt * 3.5)
            currentDim += (targetDim - currentDim) * min(1.0, dt * 5.0)
            fluidTime += dt * currentSpeed
            if crossfadeProgress < 1.0 {
                crossfadeProgress = min(1.0, crossfadeProgress + dt / 0.85)
            }
            let smoothMix = crossfadeProgress * crossfadeProgress * (3.0 - 2.0 * crossfadeProgress)
            let prevTex = previousTexture
            let currTex = currentTexture
            let t = fluidTime
            let dim = currentDim
            stateLock.unlock()

            let aspect = view.drawableSize.height > 0
                ? Float(view.drawableSize.width / view.drawableSize.height)
                : 0.46

            // Pass 1: Spatial color-lobe artwork compose -> tex256
            encodePass(
                commandBuffer: commandBuffer,
                target: tex256,
                pipeline: composePipeline
            ) { encoder in
                var params = FluidComposeParamsMirror(
                    time: t,
                    crossfade: smoothMix,
                    aspectRatio: aspect,
                    saturation: 1.12,
                    maxLuminance: 0.27
                )
                encoder.setFragmentTexture(prevTex, index: 0)
                encoder.setFragmentTexture(currTex, index: 1)
                encoder.setFragmentBytes(&params, length: MemoryLayout<FluidComposeParamsMirror>.stride, index: 0)
            }

            // Pass 2: Kawase downsample 256 -> 128
            encodePass(
                commandBuffer: commandBuffer,
                target: tex128,
                pipeline: downPipeline
            ) { encoder in
                var params = KawaseParamsMirror(texelSize: SIMD2<Float>(1.0 / 256.0, 1.0 / 256.0), offset: 2.1)
                encoder.setFragmentTexture(tex256, index: 0)
                encoder.setFragmentBytes(&params, length: MemoryLayout<KawaseParamsMirror>.stride, index: 0)
            }

            // Pass 3: Kawase downsample 128 -> 64
            encodePass(
                commandBuffer: commandBuffer,
                target: tex64,
                pipeline: downPipeline
            ) { encoder in
                var params = KawaseParamsMirror(texelSize: SIMD2<Float>(1.0 / 128.0, 1.0 / 128.0), offset: 2.65)
                encoder.setFragmentTexture(tex128, index: 0)
                encoder.setFragmentBytes(&params, length: MemoryLayout<KawaseParamsMirror>.stride, index: 0)
            }

            // Pass 4: Kawase upsample 64 -> 128
            encodePass(
                commandBuffer: commandBuffer,
                target: tex128,
                pipeline: upPipeline
            ) { encoder in
                var params = KawaseParamsMirror(texelSize: SIMD2<Float>(1.0 / 64.0, 1.0 / 64.0), offset: 1.65)
                encoder.setFragmentTexture(tex64, index: 0)
                encoder.setFragmentBytes(&params, length: MemoryLayout<KawaseParamsMirror>.stride, index: 0)
            }

            // Pass 5: Present to screen with Apple Music-style top-to-bottom velvet depth + dithering
            if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: presentPassDesc) {
                var params = PresentParamsMirror(time: t, vignetteStrength: 0.22, dimAmount: dim)
                encoder.setRenderPipelineState(presentPipeline)
                encoder.setFragmentTexture(tex128, index: 0)
                encoder.setFragmentBytes(&params, length: MemoryLayout<PresentParamsMirror>.stride, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                encoder.endEncoding()
            }

            commandBuffer.present(drawable)
            commandBuffer.commit()
        }

        private func encodePass(
            commandBuffer: MTLCommandBuffer,
            target: MTLTexture,
            pipeline: MTLRenderPipelineState,
            configure: (MTLRenderCommandEncoder) -> Void
        ) {
            let desc = MTLRenderPassDescriptor()
            desc.colorAttachments[0].texture = target
            desc.colorAttachments[0].loadAction = .dontCare
            desc.colorAttachments[0].storeAction = .store
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: desc) else { return }
            encoder.setRenderPipelineState(pipeline)
            configure(encoder)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
        }

        private static func makeOffscreenTexture(device: MTLDevice, width: Int, height: Int) -> MTLTexture? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: width,
                height: height,
                mipmapped: false
            )
            desc.usage = [.renderTarget, .shaderRead]
            desc.storageMode = .private
            return device.makeTexture(descriptor: desc)
        }

        private static func makeDefaultAmbientTexture(device: MTLDevice) -> MTLTexture? {
            let size = 16
            var pixels = [UInt8](repeating: 0, count: size * size * 4)
            for y in 0..<size {
                for x in 0..<size {
                    let fx = Float(x) / Float(size - 1)
                    let fy = Float(y) / Float(size - 1)
                    let idx = (y * size + x) * 4
                    // Deep indigo / plum / midnight ambient gradient before artwork arrives.
                    let b = UInt8(clamping: Int((0.24 + 0.16 * fx) * 255))
                    let g = UInt8(clamping: Int((0.11 + 0.12 * fy) * 255))
                    let r = UInt8(clamping: Int((0.18 + 0.18 * (1.0 - fx) * fy) * 255))
                    pixels[idx] = b
                    pixels[idx + 1] = g
                    pixels[idx + 2] = r
                    pixels[idx + 3] = 255
                }
            }
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: size,
                height: size,
                mipmapped: false
            )
            desc.usage = .shaderRead
            guard let tex = device.makeTexture(descriptor: desc) else { return nil }
            tex.replace(
                region: MTLRegionMake2D(0, 0, size, size),
                mipmapLevel: 0,
                withBytes: pixels,
                bytesPerRow: size * 4
            )
            return tex
        }

        private static func resizedCGImage(_ image: UIImage, maxDimension: Int) -> CGImage? {
            guard let src = image.cgImage else { return nil }
            let target = min(maxDimension, max(src.width, src.height))
            let width = max(16, target)
            let height = max(16, target)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return src }
            ctx.interpolationQuality = .medium
            ctx.draw(src, in: CGRect(x: 0, y: 0, width: width, height: height))
            return ctx.makeImage() ?? src
        }

        private static func resolveShaderLibrary(device: MTLDevice) -> MTLLibrary? {
            AppleMusicFluidBackgroundView.cachedLibraryLock.lock()
            if let cached = AppleMusicFluidBackgroundView.cachedLibrary {
                AppleMusicFluidBackgroundView.cachedLibraryLock.unlock()
                return cached
            }
            AppleMusicFluidBackgroundView.cachedLibraryLock.unlock()

            // Compile from the synced embedded MSL source first so dylib-only hot-reloads always
            // pick up shader tuning immediately without waiting for an external .metallib refresh.
            var resolved: MTLLibrary? = try? device.makeLibrary(source: embeddedShaderSource, options: nil)
            if resolved == nil {
                var candidates: [String] = []
                if let sibling = BundleHelper.tweakDirectoryPath() {
                    candidates.append((sibling as NSString).appendingPathComponent("KaraokeBackgroundShader.metallib"))
                }
                candidates.append("/Library/MobileSubstrate/DynamicLibraries/KaraokeBackgroundShader.metallib")
                for path in candidates where FileManager.default.fileExists(atPath: path) {
                    if let lib = try? device.makeLibrary(filepath: path),
                       lib.makeFunction(name: "am_present_fragment") != nil {
                        resolved = lib
                        break
                    }
                }
            }

            if let resolved {
                AppleMusicFluidBackgroundView.cachedLibraryLock.lock()
                AppleMusicFluidBackgroundView.cachedLibrary = resolved
                AppleMusicFluidBackgroundView.cachedLibraryLock.unlock()
            }
            return resolved
        }

        private static let embeddedShaderSource = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexOut {
            float4 position [[position]];
            float2 uv;
        };

        vertex VertexOut karaoke_bg_vertex(uint vertexID [[vertex_id]]) {
            float2 positions[4] = {
                float2(-1.0, -1.0), float2(1.0, -1.0),
                float2(-1.0,  1.0), float2(1.0,  1.0)
            };
            VertexOut out;
            float2 p = positions[vertexID];
            out.position = float4(p, 0.0, 1.0);
            out.uv = float2((p.x + 1.0) * 0.5, 1.0 - (p.y + 1.0) * 0.5);
            return out;
        }

        struct FluidComposeParams {
            float time;
            float crossfade;
            float aspectRatio;
            float saturation;
            float maxLuminance;
            float padding0;
            float padding1;
            float padding2;
        };

        struct KawaseParams {
            float2 texelSize;
            float offset;
            float padding;
        };

        struct PresentParams {
            float time;
            float vignetteStrength;
            float dimAmount;
            float padding;
        };

        static inline float2 rotate2D(float2 p, float angle) {
            float c = cos(angle);
            float s = sin(angle);
            return float2(p.x * c - p.y * s, p.x * s + p.y * c);
        }

        static inline float3 sampleBlendedArtwork(
            texture2d<float> prevTex,
            texture2d<float> currTex,
            sampler s,
            float2 uv,
            float mixFactor
        ) {
            float2 wrapped = abs(fract(uv * 0.5 + 0.5) * 2.0 - 1.0);
            float3 a = prevTex.sample(s, wrapped).rgb;
            float3 b = currTex.sample(s, wrapped).rgb;
            return mix(a, b, mixFactor);
        }

        static inline float2 radialTwist(float2 p, float strength, float radius) {
            float dist = length(p);
            float factor = exp(-dist * dist / max(radius * radius, 0.01));
            return rotate2D(p, strength * factor);
        }

        fragment float4 am_fluid_compose_fragment(
            VertexOut in [[stage_in]],
            texture2d<float> prevArt [[texture(0)]],
            texture2d<float> currArt [[texture(1)]],
            constant FluidComposeParams &params [[buffer(0)]]
        ) {
            constexpr sampler s(coord::normalized, address::mirrored_repeat, filter::linear);
            float t = params.time;
            float2 uv = in.uv;
            float2 centered = uv - 0.5;
            centered.x *= params.aspectRatio;

            float2 lobe0 = float2(0.24 + 0.24 * sin(t * 0.16), 0.22 + 0.20 * cos(t * 0.13));
            float2 lobe1 = float2(0.76 + 0.20 * cos(t * 0.14), 0.28 + 0.22 * sin(t * 0.18));
            float2 lobe2 = float2(0.28 + 0.24 * cos(t * 0.12 + 1.4), 0.78 + 0.18 * sin(t * 0.15));
            float2 lobe3 = float2(0.74 + 0.22 * sin(t * 0.13 + 2.3), 0.76 + 0.20 * cos(t * 0.16));

            float w0 = exp(-dot(uv - lobe0, uv - lobe0) * 2.1);
            float w1 = exp(-dot(uv - lobe1, uv - lobe1) * 2.0);
            float w2 = exp(-dot(uv - lobe2, uv - lobe2) * 2.1);
            float w3 = exp(-dot(uv - lobe3, uv - lobe3) * 2.2);
            float wSum = max(0.0001, w0 + w1 + w2 + w3);

            float2 p0 = rotate2D(radialTwist(centered * 0.52, 0.90 * sin(t * 0.12), 0.95), t * 0.10) + float2(0.32, 0.32);
            float2 p1 = rotate2D(radialTwist(centered * 0.48, -0.95 * cos(t * 0.11), 0.90), -t * 0.12 + 1.57) + float2(0.68, 0.34);
            float2 p2 = rotate2D(radialTwist(centered * 0.46, 0.85 * sin(t * 0.10 + 2.1), 0.95), t * 0.11 + 3.14) + float2(0.34, 0.68);
            float2 p3 = rotate2D(radialTwist(centered * 0.55, -0.80 * cos(t * 0.12 + 0.8), 1.00), -t * 0.09 + 4.71) + float2(0.68, 0.70);

            float3 c0 = sampleBlendedArtwork(prevArt, currArt, s, p0, params.crossfade);
            float3 c1 = sampleBlendedArtwork(prevArt, currArt, s, p1, params.crossfade);
            float3 c2 = sampleBlendedArtwork(prevArt, currArt, s, p2, params.crossfade);
            float3 c3 = sampleBlendedArtwork(prevArt, currArt, s, p3, params.crossfade);

            float3 color = (c0 * w0 + c1 * w1 + c2 * w2 + c3 * w3) / wSum;

            float luma = dot(color, float3(0.2126, 0.7152, 0.0722));
            color = mix(float3(luma), color, params.saturation);
            color = max(color, 0.0);

            // Softly tame neon single-channel chroma (e.g. vivid red/blue covers) into Apple Music velvet tones.
            float maxC = max(color.r, max(color.g, color.b));
            float minC = min(color.r, min(color.g, color.b));
            float chroma = maxC - minC;
            if (chroma > 0.38) {
                float tame = clamp((chroma - 0.38) * 0.42, 0.0, 0.26);
                float neutral = mix(luma, maxC * 0.55, 0.45);
                color = mix(color, float3(neutral), tame);
            }

            color = pow(clamp(color, 0.0, 1.0), float3(1.18));
            color *= 0.78;

            // Clamp both perceptual luminance AND peak channel so vivid red/blue covers never glow neon.
            float postMax = max(color.r, max(color.g, color.b));
            if (postMax > 0.54) {
                float targetPeak = 0.54 + (postMax - 0.54) * 0.16;
                color *= targetPeak / max(postMax, 0.0001);
            }
            float postLuma = dot(color, float3(0.2126, 0.7152, 0.0722));
            if (postLuma > params.maxLuminance) {
                float target = params.maxLuminance + (postLuma - params.maxLuminance) * 0.22;
                color *= target / max(postLuma, 0.0001);
            } else if (postLuma < 0.065) {
                color += float3(0.036, 0.038, 0.050) * (1.0 - postLuma / 0.065);
            }

            return float4(clamp(color, 0.0, 1.0), 1.0);
        }

        fragment float4 am_kawase_down_fragment(
            VertexOut in [[stage_in]],
            texture2d<float> sourceTex [[texture(0)]],
            constant KawaseParams &params [[buffer(0)]]
        ) {
            constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 halfPixel = params.texelSize * params.offset;
            float4 sum = sourceTex.sample(s, in.uv) * 4.0;
            sum += sourceTex.sample(s, in.uv - halfPixel);
            sum += sourceTex.sample(s, in.uv + halfPixel);
            sum += sourceTex.sample(s, in.uv + float2(halfPixel.x, -halfPixel.y));
            sum += sourceTex.sample(s, in.uv - float2(halfPixel.x, -halfPixel.y));
            return sum * 0.125;
        }

        fragment float4 am_kawase_up_fragment(
            VertexOut in [[stage_in]],
            texture2d<float> sourceTex [[texture(0)]],
            constant KawaseParams &params [[buffer(0)]]
        ) {
            constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 hp = params.texelSize * params.offset;
            float4 sum = float4(0.0);
            sum += sourceTex.sample(s, in.uv + float2(-hp.x * 2.0, 0.0));
            sum += sourceTex.sample(s, in.uv + float2(-hp.x,  hp.y)) * 2.0;
            sum += sourceTex.sample(s, in.uv + float2(0.0,    hp.y * 2.0));
            sum += sourceTex.sample(s, in.uv + float2( hp.x,  hp.y)) * 2.0;
            sum += sourceTex.sample(s, in.uv + float2( hp.x * 2.0, 0.0));
            sum += sourceTex.sample(s, in.uv + float2( hp.x, -hp.y)) * 2.0;
            sum += sourceTex.sample(s, in.uv + float2(0.0,   -hp.y * 2.0));
            sum += sourceTex.sample(s, in.uv + float2(-hp.x, -hp.y)) * 2.0;
            return sum / 12.0;
        }

        fragment float4 am_present_fragment(
            VertexOut in [[stage_in]],
            texture2d<float> blurredTex [[texture(0)]],
            constant PresentParams &params [[buffer(0)]]
        ) {
            constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
            float3 color = blurredTex.sample(s, in.uv).rgb;
            // Subtle Apple Music vertical gradient: richer upper canvas gently grounding darker toward the bottom controls.
            float verticalDepth = mix(1.0, 0.68, smoothstep(0.18, 1.0, in.uv.y));
            float topSoft = mix(0.88, 1.0, smoothstep(0.0, 0.16, in.uv.y));
            float shade = mix(1.0, verticalDepth * topSoft, 0.65 + params.vignetteStrength * 0.6);
            color *= shade * (1.0 - params.dimAmount);
            float2 seed = in.position.xy + fract(params.time) * 17.0;
            float n1 = fract(sin(dot(seed, float2(12.9898, 78.233))) * 43758.5453);
            float n2 = fract(sin(dot(seed + 1.37, float2(39.3468, 11.135))) * 24634.6345);
            float dither = (n1 + n2 - 1.0) / 255.0;
            return float4(clamp(color + dither, 0.0, 1.0), 1.0);
        }
        """
    }
}
