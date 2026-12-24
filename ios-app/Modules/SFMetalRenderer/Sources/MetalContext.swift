import Metal
import Foundation
import os

/// Owns the MTLDevice, dual command queues (120Hz display queue + async compute bake queue),
/// and precompiled Metal 3 render/compute pipeline states from `default.metallib`.
public final class MetalContext {
    private static let logger = Logger(subsystem: "com.sampifolio.ipad", category: "MetalContext")
    public private(set) static var lastInitError: String?

    public let device: MTLDevice
    public let displayQueue: MTLCommandQueue
    public let computeBakeQueue: MTLCommandQueue
    public let library: MTLLibrary

    // Render pipelines (single-pass frame compositor)
    public let paperBackdropPipeline: MTLRenderPipelineState
    public let tileQuadPipeline: MTLRenderPipelineState
    public let liveStrokePipeline: MTLRenderPipelineState
    public let hoverReticlePipeline: MTLRenderPipelineState

    // Compute pipelines (Vello-inspired 3-stage analytical vector rasterizer)
    public let pathFlattenPipeline: MTLComputePipelineState
    public let tileBinningPipeline: MTLComputePipelineState
    public let fineRasterAAPipeline: MTLComputePipelineState

    public let linearSampler: MTLSamplerState

    public init?(pixelFormat: MTLPixelFormat = .bgra8Unorm) {
        Self.lastInitError = nil
        guard let device = MTLCreateSystemDefaultDevice() else {
            Self.recordError("MTLCreateSystemDefaultDevice() returned nil")
            return nil
        }
        guard let displayQueue = device.makeCommandQueue(),
              let computeBakeQueue = device.makeCommandQueue() else {
            Self.recordError("Failed to create Metal command queues")
            return nil
        }
        guard let library = device.makeDefaultLibrary() else {
            Self.recordError("Failed to load default.metallib")
            return nil
        }

        self.device = device
        self.displayQueue = displayQueue
        self.computeBakeQueue = computeBakeQueue
        self.library = library

        let samplerDesc = MTLSamplerDescriptor()
        samplerDesc.minFilter = .linear
        samplerDesc.magFilter = .linear
        samplerDesc.sAddressMode = .clampToEdge
        samplerDesc.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDesc) else {
            Self.recordError("Failed to create linear sampler state")
            return nil
        }
        self.linearSampler = sampler

        do {
            self.paperBackdropPipeline = try Self.makePipeline(
                device: device, library: library,
                vertex: "paper_backdrop_vs", fragment: "paper_backdrop_fs",
                pixelFormat: pixelFormat, blending: false
            )
            self.tileQuadPipeline = try Self.makePipeline(
                device: device, library: library,
                vertex: "tile_quad_vs", fragment: "tile_quad_fs",
                pixelFormat: pixelFormat, blending: true
            )
            self.liveStrokePipeline = try Self.makePipeline(
                device: device, library: library,
                vertex: "live_stroke_vs", fragment: "live_stroke_fs",
                pixelFormat: pixelFormat, blending: true
            )
            self.hoverReticlePipeline = try Self.makePipeline(
                device: device, library: library,
                vertex: "hover_reticle_vs", fragment: "hover_reticle_fs",
                pixelFormat: pixelFormat, blending: true
            )

            guard let flattenFn = library.makeFunction(name: "path_flatten_cs"),
                  let binFn = library.makeFunction(name: "tile_binning_cs"),
                  let fineFn = library.makeFunction(name: "fine_raster_aa_cs") else {
                Self.recordError("Missing compute shader entry point in default.metallib")
                return nil
            }
            self.pathFlattenPipeline = try device.makeComputePipelineState(function: flattenFn)
            self.tileBinningPipeline = try device.makeComputePipelineState(function: binFn)
            self.fineRasterAAPipeline = try device.makeComputePipelineState(function: fineFn)
        } catch {
            Self.recordError("Metal pipeline creation failed: \(error.localizedDescription)")
            return nil
        }
    }

    private static func recordError(_ message: String) {
        lastInitError = message
        logger.error("\(message, privacy: .public)")
    }

    private static func makePipeline(
        device: MTLDevice,
        library: MTLLibrary,
        vertex: String,
        fragment: String,
        pixelFormat: MTLPixelFormat,
        blending: Bool
    ) throws -> MTLRenderPipelineState {
        let desc = MTLRenderPipelineDescriptor()
        guard let vFn = library.makeFunction(name: vertex) else {
            throw NSError(
                domain: "SFMetalRenderer",
                code: 1001,
                userInfo: [NSLocalizedDescriptionKey: "Missing vertex shader: \(vertex)"]
            )
        }
        guard let fFn = library.makeFunction(name: fragment) else {
            throw NSError(
                domain: "SFMetalRenderer",
                code: 1002,
                userInfo: [NSLocalizedDescriptionKey: "Missing fragment shader: \(fragment)"]
            )
        }
        desc.vertexFunction = vFn
        desc.fragmentFunction = fFn
        if let att = desc.colorAttachments[0] {
            att.pixelFormat = pixelFormat
            if blending {
                att.isBlendingEnabled = true
                att.rgbBlendOperation = .add
                att.alphaBlendOperation = .add
                att.sourceRGBBlendFactor = .one
                att.destinationRGBBlendFactor = .oneMinusSourceAlpha
                att.sourceAlphaBlendFactor = .one
                att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
        }
        return try device.makeRenderPipelineState(descriptor: desc)
    }
}
