import Foundation
import AppKit
import CoreVideo
import Metal
import QuartzCore

/// Zero-copy Metal renderer supporting 8-bit BGRA, 10-bit BGR10A2, and 16-bit Float EDR/HDR
/// over `CAMetalLayer` with Display P3 color space and VSync presentation.
@MainActor
public final class TDMetalSurfaceView: NSView {
    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    struct FitUniforms {
        float2 scale;
    };

    vertex VertexOut td_vertex(uint vid [[vertex_id]], constant FitUniforms &u [[buffer(0)]]) {
        const float2 positions[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        const float2 texCoords[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };
        VertexOut out;
        out.position = float4(positions[vid] * u.scale, 0.0, 1.0);
        out.texCoord = texCoords[vid];
        return out;
    }

    fragment float4 td_fragment(VertexOut in [[stage_in]],
                                texture2d<float> tex [[texture(0)]]) {
        constexpr sampler linearSampler(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
        return tex.sample(linearSampler, in.texCoord);
    }
    """

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private var textureCache: CVMetalTextureCache?
    private let metalLayer: CAMetalLayer
    public private(set) var edrEnabled: Bool

    public init?(frame frameRect: NSRect, edrEnabled: Bool = true) {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else {
            return nil
        }

        let library: MTLLibrary
        do {
            library = try dev.makeLibrary(source: Self.shaderSource, options: nil)
        } catch {
            return nil
        }
        guard let vFn = library.makeFunction(name: "td_vertex"),
              let fFn = library.makeFunction(name: "td_fragment") else {
            return nil
        }

        let outputPixelFormat: MTLPixelFormat = edrEnabled ? .rgba16Float : .bgra8Unorm
        let pipeDesc = MTLRenderPipelineDescriptor()
        pipeDesc.vertexFunction = vFn
        pipeDesc.fragmentFunction = fFn
        pipeDesc.colorAttachments[0].pixelFormat = outputPixelFormat

        let pipeState: MTLRenderPipelineState
        do {
            pipeState = try dev.makeRenderPipelineState(descriptor: pipeDesc)
        } catch {
            return nil
        }

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &cache)

        let layer = CAMetalLayer()
        layer.device = dev
        layer.pixelFormat = outputPixelFormat
        layer.framebufferOnly = true
        // Disable VSync blocking so frames scan out immediately (cuts 8-16ms presentation latency!)
        layer.displaySyncEnabled = false
        layer.maximumDrawableCount = 2
        layer.wantsExtendedDynamicRangeContent = edrEnabled
        layer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        layer.backgroundColor = CGColor.black
        layer.isOpaque = true
        layer.actions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "contentsScale": NSNull(),
            "drawableSize": NSNull()
        ]

        self.device = dev
        self.commandQueue = queue
        self.pipelineState = pipeState
        self.textureCache = cache
        self.metalLayer = layer
        self.edrEnabled = edrEnabled

        super.init(frame: frameRect)
        self.wantsLayer = true
        self.layer = layer
        updateDrawableGeometry()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layout() {
        super.layout()
        updateDrawableGeometry()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableGeometry()
    }

    private func updateDrawableGeometry() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        metalLayer.contentsScale = scale
        let w = max(1, Int((bounds.width * scale).rounded()))
        let h = max(1, Int((bounds.height * scale).rounded()))
        if Int(metalLayer.drawableSize.width) != w || Int(metalLayer.drawableSize.height) != h {
            metalLayer.drawableSize = CGSize(width: w, height: h)
        }
    }

    public static func metalPixelFormat(for cvFormat: OSType) -> MTLPixelFormat? {
        switch cvFormat {
        case kCVPixelFormatType_32BGRA:
            return .bgra8Unorm
        case kCVPixelFormatType_ARGB2101010LEPacked:
            return .bgr10a2Unorm
        case kCVPixelFormatType_64RGBAHalf:
            return .rgba16Float
        default:
            return nil
        }
    }

    /// Renders an 8-bit, 10-bit (`ARGB2101010LEPacked`), or 16-bit Float (`64RGBAHalf`)
    /// `CVPixelBuffer` directly onto the `CAMetalLayer` drawable with zero CPU pixel copies.
    @discardableResult
    public func render(pixelBuffer: CVPixelBuffer) -> Bool {
        guard let cache = textureCache else { return false }
        let cvFmt = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard let mtlFmt = Self.metalPixelFormat(for: cvFmt) else { return false }

        let texW = CVPixelBufferGetWidth(pixelBuffer)
        let texH = CVPixelBufferGetHeight(pixelBuffer)
        guard texW > 0, texH > 0 else { return false }

        updateDrawableGeometry()

        var cvTex: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            mtlFmt,
            texW,
            texH,
            0,
            &cvTex
        )
        guard status == kCVReturnSuccess,
              let cvTex,
              let inputTexture = CVMetalTextureGetTexture(cvTex),
              let drawable = metalLayer.nextDrawable(),
              let cmdBuffer = commandQueue.makeCommandBuffer()
        else {
            return false
        }

        // Aspect-fit scale calculation
        let dstW = max(1.0, Float(metalLayer.drawableSize.width))
        let dstH = max(1.0, Float(metalLayer.drawableSize.height))
        let srcAspect = Float(texW) / Float(texH)
        let dstAspect = dstW / dstH
        var scale = SIMD2<Float>(1.0, 1.0)
        if srcAspect > dstAspect {
            scale.y = dstAspect / srcAspect
        } else if srcAspect < dstAspect {
            scale.x = srcAspect / dstAspect
        }

        let passDesc = MTLRenderPassDescriptor()
        passDesc.colorAttachments[0].texture = drawable.texture
        passDesc.colorAttachments[0].loadAction = .clear
        passDesc.colorAttachments[0].storeAction = .store
        passDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

        guard let encoder = cmdBuffer.makeRenderCommandEncoder(descriptor: passDesc) else {
            return false
        }
        encoder.setRenderPipelineState(pipelineState)
        encoder.setVertexBytes(&scale, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
        encoder.setFragmentTexture(inputTexture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        cmdBuffer.present(drawable)
        cmdBuffer.commit()
        return true
    }

    public func flushCache() {
        if let cache = textureCache {
            CVMetalTextureCacheFlush(cache, 0)
        }
    }
}
