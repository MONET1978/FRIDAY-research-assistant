import AppKit
import Foundation
import Metal
import MetalKit
import QuartzCore
import SwiftUI
import simd

// MARK: - Render state

struct OrbRenderState {
    var phase: OrbPhase = .listening
    var micLevel: Float = 0
    var hover: Float = 0
    var cursorActive: Bool = false
    var cursorNDC: SIMD2<Float> = .zero
    var palette: Palette = .obsidian
    var glowStrength: Float = 1.0
    var particleCount: Int = 1500
}

// MARK: - Metal renderer

final class OrbRenderer: NSObject, MTKViewDelegate {
    private struct Uniforms {
        var viewport: SIMD4<Float>    // x: pointScale, y: time, z: brightness, w: hover
        var geometry: SIMD4<Float>    // x: body radius, y: glow radius, z: glow strength, w: pulse
        var cursor: SIMD4<Float>      // x, y: cursor NDC, z: active
        var bodyColor: SIMD4<Float>
        var pointColor: SIMD4<Float>
        var highlightColor: SIMD4<Float>
        var glowColor: SIMD4<Float>
    }

    private struct ParticleGPU {
        var pos: SIMD2<Float>
        var size: Float
        var pad: Float = 0
        var color: SIMD4<Float>
    }

    private struct SimParticle {
        var kind: UInt8       // 0 surface, 1 outer ring, 2 dust, 3 core
        var ring: UInt8
        var dir: SIMD3<Float>
        var phase: Float
        var speed: Float
        var size: Float
        var alpha: Float
        var scatter: Float
        var tint: Float
        var radius: Float
        var angle: Float
        var twinkleSpeed: Float
    }

    var state = OrbRenderState() {
        didSet {
            if state.particleCount != simParticles.count {
                rebuildParticles(count: state.particleCount)
            }
            cachePaletteIfNeeded(state.palette)
        }
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private var glowPipeline: MTLRenderPipelineState!
    private var bodyPipeline: MTLRenderPipelineState!
    private var particlePipeline: MTLRenderPipelineState!
    private var particleBuffer: MTLBuffer?
    private var gpuParticles: [ParticleGPU] = []
    private var simParticles: [SimParticle] = []

    private var paletteKey = ""
    private var bodyRGB = SIMD3<Float>(0.03, 0.03, 0.04)
    private var pointRGB = SIMD3<Float>(0.72, 0.74, 0.79)
    private var highlightRGB = SIMD3<Float>(0.96, 0.95, 0.92)
    private var glowRGB = SIMD3<Float>(0.49, 0.53, 0.72)

    private var lastFrameTime: CFTimeInterval = CACurrentMediaTime()
    private var time: Float = 0
    private var yaw: Float = 0.45
    private var pitchClock: Float = 0.4
    private var rollClock: Float = 0.0
    private var ringAngles: [Float] = [0, 0, 0, 0]
    private var energy: Float = 0.95
    private var glow: Float = 0.92
    private var smoothedMic: Float = 0
    private var surfaceRadius: Float = 0.832
    private var pointScale: Float = 340
    private var paletteRNGSeed: UInt64 = 0

    private let bodyRadius: Float = 0.78
    private let glowRadius: Float = 0.95
    private let maxNdcRadius: Float = 0.945
    private let ringRadii: [Float] = [0.882, 0.917, 0.864]
    private let ringBaseSpeeds: [Float] = [0.50, -0.38, 0.30, 5.2]
    private let ringMatrices: [simd_float3x3]

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float4 viewport;    // x: pointScale, y: time, z: brightness, w: hover
        float4 geometry;    // x: bodyRadius, y: glowRadius, z: glowStrength, w: pulse
        float4 cursor;      // x, y: cursor in NDC, z: active
        float4 bodyColor;
        float4 pointColor;
        float4 highlightColor;
        float4 glowColor;
    };

    struct FSOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex FSOut fullscreenVertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        FSOut o;
        o.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        o.uv = p;
        return o;
    }

    fragment float4 glowFragment(FSOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
        float2 p = in.uv * 2.0 - 1.0;
        float r = length(p) / max(u.geometry.y, 0.001);
        float core = exp(-r * r * 3.2);
        float halo = exp(-r * r * 0.8);
        float edge = 1.0 - smoothstep(0.84, 1.06, length(p));
        float alpha = (core * 0.24 + halo * 0.20) * u.geometry.z * u.viewport.z
                    * (0.86 + 0.20 * u.viewport.w) * edge;
        alpha = clamp(alpha, 0.0, 0.95);
        return float4(u.glowColor.rgb * alpha, alpha);
    }

    fragment float4 bodyFragment(FSOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
        float2 p = in.uv * 2.0 - 1.0;
        float R = u.geometry.x;
        float2 q = p / R;
        float r = length(q);
        if (r > 1.0) discard_fragment();
        float aa = 2.0 / (u.viewport.x * R);
        float edge = 1.0 - smoothstep(1.0 - aa, 1.0, r);
        float z = sqrt(max(0.0, 1.0 - r * r));
        float3 n = float3(q.x, q.y, z);
        float3 L = normalize(float3(-0.45, 0.55, 0.72));
        float diff = clamp(dot(n, L), 0.0, 1.0);
        float spec = pow(clamp(dot(reflect(-L, n), float3(0.0, 0.0, 1.0)), 0.0, 1.0), 26.0);
        float rim = pow(1.0 - z, 2.4);
        float3 col = u.bodyColor.rgb
            + u.pointColor.rgb * (0.032 * diff)
            + u.highlightColor.rgb * (0.14 * spec)
            + u.glowColor.rgb * (0.22 * rim * u.geometry.z);
        col += u.glowColor.rgb * (exp(-r * r * 7.0) * 0.045 * u.geometry.w);
        float alpha = (0.93 + 0.04 * rim) * edge;
        return float4(col * alpha, alpha);
    }

    struct ParticleIn {
        float2 pos;
        float size;
        float pad;
        float4 color;
    };

    struct ParticleOut {
        float4 position [[position]];
        float pointSize [[point_size]];
        float4 color;
    };

    vertex ParticleOut particleVertex(uint vid [[vertex_id]],
                                      constant ParticleIn *parts [[buffer(0)]],
                                      constant Uniforms &u [[buffer(1)]]) {
        ParticleIn p = parts[vid];
        ParticleOut o;
        o.position = float4(p.pos, 0.0, 1.0);
        o.pointSize = clamp(p.size * u.viewport.x, 1.25, 64.0);
        o.color = p.color * u.viewport.z;
        return o;
    }

    fragment float4 particleFragment(ParticleOut in [[stage_in]], float2 pointCoord [[point_coord]]) {
        float2 d = pointCoord * 2.0 - 1.0;
        float r2 = dot(d, d);
        if (r2 > 1.0) discard_fragment();
        float falloff = exp(-r2 * 4.2);
        float edge = 1.0 - smoothstep(0.72, 1.0, sqrt(r2));
        float hot = exp(-r2 * 18.0) * 0.55;
        float a = clamp((falloff * 0.72 + hot) * edge, 0.0, 1.0);
        return float4(in.color.rgb * a, in.color.a * a);
    }
    """

    init?(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        self.device = device
        guard let queue = device.makeCommandQueue() else { return nil }
        self.commandQueue = queue
        self.ringMatrices = [
            simd_mul(Self.rotationZ(-0.38), simd_mul(Self.rotationX(0.46), Self.rotationY(0.20))),
            simd_mul(Self.rotationZ(0.52), simd_mul(Self.rotationX(-0.60), Self.rotationY(-0.30))),
            simd_mul(Self.rotationZ(-0.12), simd_mul(Self.rotationX(1.06), Self.rotationY(0.55))),
            simd_mul(Self.rotationZ(0.35), Self.rotationX(0.92))
        ]
        super.init()

        do {
            let library = try device.makeLibrary(source: Self.shaderSource, options: nil)
            guard let fullscreen = library.makeFunction(name: "fullscreenVertex"),
                  let glowFrag = library.makeFunction(name: "glowFragment"),
                  let bodyFrag = library.makeFunction(name: "bodyFragment"),
                  let particleVert = library.makeFunction(name: "particleVertex"),
                  let particleFrag = library.makeFunction(name: "particleFragment") else {
                Log.error("Metal shader functions missing")
                return nil
            }
            glowPipeline = try Self.makePipeline(device: device, pixelFormat: pixelFormat,
                                                 vertex: fullscreen, fragment: glowFrag, additive: true)
            bodyPipeline = try Self.makePipeline(device: device, pixelFormat: pixelFormat,
                                                 vertex: fullscreen, fragment: bodyFrag, additive: false)
            particlePipeline = try Self.makePipeline(device: device, pixelFormat: pixelFormat,
                                                     vertex: particleVert, fragment: particleFrag, additive: true)
        } catch {
            Log.error("Metal pipeline setup failed: \(error.localizedDescription)")
            return nil
        }

        cachePaletteIfNeeded(state.palette)
        rebuildParticles(count: state.particleCount)
    }

    // MARK: Pipeline

    private static func makePipeline(
        device: MTLDevice,
        pixelFormat: MTLPixelFormat,
        vertex: MTLFunction,
        fragment: MTLFunction,
        additive: Bool
    ) throws -> MTLRenderPipelineState {
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.colorAttachments[0].pixelFormat = pixelFormat
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].rgbBlendOperation = .add
        desc.colorAttachments[0].alphaBlendOperation = .add
        if additive {
            desc.colorAttachments[0].sourceRGBBlendFactor = .one
            desc.colorAttachments[0].destinationRGBBlendFactor = .one
            desc.colorAttachments[0].sourceAlphaBlendFactor = .one
            desc.colorAttachments[0].destinationAlphaBlendFactor = .one
        } else {
            // Premultiplied alpha "over" for the solid orb body.
            desc.colorAttachments[0].sourceRGBBlendFactor = .one
            desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            desc.colorAttachments[0].sourceAlphaBlendFactor = .one
            desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        return try device.makeRenderPipelineState(descriptor: desc)
    }

    // MARK: Math

    private static func rotationX(_ angle: Float) -> simd_float3x3 {
        let c = cos(angle), s = sin(angle)
        return simd_float3x3(columns: (SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, c, s), SIMD3<Float>(0, -s, c)))
    }

    private static func rotationY(_ angle: Float) -> simd_float3x3 {
        let c = cos(angle), s = sin(angle)
        return simd_float3x3(columns: (SIMD3<Float>(c, 0, -s), SIMD3<Float>(0, 1, 0), SIMD3<Float>(s, 0, c)))
    }

    private static func rotationZ(_ angle: Float) -> simd_float3x3 {
        let c = cos(angle), s = sin(angle)
        return simd_float3x3(columns: (SIMD3<Float>(c, s, 0), SIMD3<Float>(-s, c, 0), SIMD3<Float>(0, 0, 1)))
    }

    private static func rgb(_ hex: String) -> SIMD3<Float> {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let raw = UInt32(value, radix: 16) else { return SIMD3<Float>(0.8, 0.8, 0.85) }
        return SIMD3<Float>(Float((raw >> 16) & 0xFF) / 255.0,
                            Float((raw >> 8) & 0xFF) / 255.0,
                            Float(raw & 0xFF) / 255.0)
    }

    @inline(__always) private func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
        let c = max(0, min(1, t))
        return a + (b - a) * c
    }

    private func cachePaletteIfNeeded(_ palette: Palette) {
        let key = palette.body + palette.point + palette.highlight + palette.glow
        guard key != paletteKey else { return }
        paletteKey = key
        bodyRGB = Self.rgb(palette.body)
        pointRGB = Self.rgb(palette.point)
        highlightRGB = Self.rgb(palette.highlight)
        glowRGB = Self.rgb(palette.glow)
    }

    // MARK: Particle population

    private func rebuildParticles(count: Int) {
        let total = max(300, min(3200, count))
        var rng = SeededRNG(seed: 0xA37E_2026)
        var particles: [SimParticle] = []
        particles.reserveCapacity(total)
        let goldenAngle: Float = 2.39996323

        let nSurface = Int(Float(total) * 0.62)
        let nOuter = Int(Float(total) * 0.20)
        let nDust = Int(Float(total) * 0.13)
        let nCore = max(24, total - nSurface - nOuter - nDust)

        // Surface: Fibonacci sphere with a little jitter so it never looks like a grid.
        for i in 0..<nSurface {
            let y = 1 - 2 * (Float(i) + 0.5) / Float(nSurface)
            let r = sqrt(max(0, 1 - y * y))
            let theta = goldenAngle * Float(i) + rng.next() * 0.35
            var dir = SIMD3<Float>(cos(theta) * r, y, sin(theta) * r)
            dir += SIMD3<Float>(rng.next() - 0.5, rng.next() - 0.5, rng.next() - 0.5) * 0.11
            dir = simd_normalize(dir)
            particles.append(SimParticle(
                kind: 0, ring: 0, dir: dir,
                phase: rng.next() * 6.2831853,
                speed: 0.85 + rng.next() * 0.3,
                size: 0.0044 + rng.next() * 0.0052,
                alpha: 0.42 + rng.next() * 0.52,
                scatter: 0.018 + rng.next() * 0.075,
                tint: rng.next(),
                radius: 0.832,
                angle: 0,
                twinkleSpeed: 0.7 + rng.next() * 1.9
            ))
        }

        // Outer rings: tilted arcs of orbiting motes.
        for i in 0..<nOuter {
            let ring = i % 3
            particles.append(SimParticle(
                kind: 1, ring: UInt8(ring), dir: .zero,
                phase: rng.next() * 6.2831853,
                speed: 0.86 + rng.next() * 0.28,
                size: 0.0032 + rng.next() * 0.0032,
                alpha: 0.34 + rng.next() * 0.42,
                scatter: 0,
                tint: rng.next(),
                radius: ringRadii[ring] * (0.985 + rng.next() * 0.032),
                angle: rng.next() * 6.2831853,
                twinkleSpeed: 0.9 + rng.next() * 2.2
            ))
        }

        // Core: fast, hot points swirling just behind the dark glass.
        for _ in 0..<nCore {
            particles.append(SimParticle(
                kind: 3, ring: 3, dir: .zero,
                phase: rng.next() * 6.2831853,
                speed: 0.65 + rng.next() * 0.8,
                size: 0.0034 + rng.next() * 0.0042,
                alpha: 0.50 + rng.next() * 0.45,
                scatter: 0,
                tint: rng.next(),
                radius: 0.035 + rng.next() * 0.135,
                angle: rng.next() * 6.2831853,
                twinkleSpeed: 1.4 + rng.next() * 2.8
            ))
        }

        // Dust: tiny far-away sparks that make the halo feel alive.
        for _ in 0..<nDust {
            var dir = SIMD3<Float>(rng.next() * 2 - 1, rng.next() * 2 - 1, rng.next() * 2 - 1)
            if simd_length_squared(dir) < 0.001 { dir = SIMD3<Float>(1, 0, 0) }
            dir = simd_normalize(dir)
            particles.append(SimParticle(
                kind: 2, ring: 0, dir: dir,
                phase: rng.next() * 6.2831853,
                speed: 0.6 + rng.next() * 0.8,
                size: 0.0026 + rng.next() * 0.0024,
                alpha: 0.14 + rng.next() * 0.24,
                scatter: 0.015 + rng.next() * 0.035,
                tint: rng.next(),
                radius: 0.84 + rng.next() * 0.09,
                angle: 0,
                twinkleSpeed: 0.5 + rng.next() * 1.8
            ))
        }

        simParticles = particles
        gpuParticles = Array(repeating: ParticleGPU(pos: .zero, size: 0, color: .zero), count: particles.count)
        let needed = particles.count * MemoryLayout<ParticleGPU>.stride
        if particleBuffer == nil || particleBuffer!.length < needed {
            particleBuffer = device.makeBuffer(length: needed, options: .storageModeShared)
        }
        Log.info("particle population rebuilt: \(particles.count) points (surface \(nSurface), rings \(nOuter), dust \(nDust), core \(nCore))")
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        pointScale = max(Float(size.height), 340)
    }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        var dt = Float(now - lastFrameTime)
        lastFrameTime = now
        if dt < 0 { dt = 0 }
        dt = min(dt, 0.05)

        if view.drawableSize.height > 0 {
            pointScale = max(Float(view.drawableSize.height), 340)
        }
        updateSimulation(dt: dt)
        encodeFrame(in: view)
    }

    // MARK: Simulation

    private func updateSimulation(dt: Float) {
        guard !simParticles.isEmpty else { return }
        time += dt

        // Smoothed state values.
        let phase = state.phase
        let idleBreath: Float = phase == .listening ? 0.055 + 0.045 * sin(time * 1.25) : 0
        let effectiveMic = max(state.micLevel, idleBreath)
        smoothedMic += (effectiveMic - smoothedMic) * min(1, dt * 7.0)

        let targetEnergy: Float
        switch phase {
        case .paused: targetEnergy = 0.54
        case .listening: targetEnergy = 0.94 + 0.42 * smoothedMic
        case .thinking: targetEnergy = 1.36
        case .speaking: targetEnergy = 1.25
        }
        energy += (targetEnergy - energy) * min(1, dt * 3.0)

        let baseGlow: Float
        switch phase {
        case .paused: baseGlow = 0.62
        case .listening: baseGlow = 0.92
        case .thinking: baseGlow = 1.12
        case .speaking: baseGlow = 1.02
        }
        let speakPulse: Float = phase == .speaking ? (0.94 + 0.10 * sin(time * 9.0)) : 1.0
        let thinkPulse: Float = phase == .thinking ? (1.0 + 0.06 * sin(time * 4.2)) : 1.0
        let targetGlow = baseGlow * max(0.3, state.glowStrength) * (1 + 0.36 * smoothedMic)
            * (1 + 0.14 * state.hover) * speakPulse * thinkPulse
        glow += (targetGlow - glow) * min(1, dt * 4.0)

        let motion: Float
        switch phase {
        case .paused: motion = 0.42
        case .listening: motion = 0.92 + 0.20 * smoothedMic
        case .thinking: motion = 1.70
        case .speaking: motion = 1.28
        }
        yaw += dt * (0.08 + 0.10 * motion)
        pitchClock += dt * (0.12 + 0.08 * motion)
        rollClock += dt * 0.11
        for i in 0..<ringAngles.count {
            ringAngles[i] += dt * ringBaseSpeeds[i] * motion
        }

        let targetRadius: Float
        switch phase {
        case .paused: targetRadius = 0.824 + 0.012 * sin(time * 0.55)
        case .listening: targetRadius = 0.832 + 0.026 * smoothedMic + 0.012 * sin(time * 0.85)
        case .thinking: targetRadius = 0.786 + 0.014 * sin(time * 2.3)
        case .speaking: targetRadius = 0.834 + 0.020 * sin(time * 5.2) + 0.018 * smoothedMic
        }
        surfaceRadius += (targetRadius - surfaceRadius) * min(1, dt * 4.0)

        let pitch = sin(pitchClock) * 0.27
        let roll = sin(rollClock) * 0.12
        let surfaceRot = simd_mul(Self.rotationZ(roll), simd_mul(Self.rotationX(pitch), Self.rotationY(yaw)))
        let dustRot = Self.rotationY(yaw * 0.42 + time * 0.035)

        let scatterFactor: Float
        switch phase {
        case .paused: scatterFactor = 0.22
        case .thinking: scatterFactor = 0.32
        case .listening: scatterFactor = 0.92
        case .speaking: scatterFactor = 1.12
        }
        let cursor = state.cursorNDC
        let cursorActive = state.cursorActive
        let cursorRadius: Float = 0.34
        let count = simParticles.count
        for i in 0..<count {
            let p = simParticles[i]
            var pos3 = SIMD3<Float>.zero
            var zn: Float = 0
            var col = pointRGB
            var alpha: Float = 0
            var size: Float = 0
            var twinkle: Float = 1
            var skipCursor = false

            switch p.kind {
            case 0:
                // Surface point.
                let dir = simd_mul(surfaceRot, p.dir)
                let wobble = sin(time * 0.9 + p.phase * 2.3)
                let wave = powf(max(0, sin(time * 0.33 + p.phase * 1.7)), 3.0)
                let radius = surfaceRadius * (1 + 0.024 * wobble) + p.scatter * scatterFactor * wave
                pos3 = dir * radius
                zn = max(-1, min(1, dir.z))
                twinkle = 0.76 + 0.24 * sin(time * p.twinkleSpeed + p.phase * 3.7)
                let front = 0.5 + 0.5 * zn
                let depth = 0.36 + 0.64 * front
                let tw = 0.72 + 0.28 * max(0, twinkle)
                let mixT = 0.22 + 0.34 * p.tint + 0.36 * front + 0.16 * (twinkle - 0.76)
                col = mix(pointRGB, highlightRGB, mixT)
                alpha = p.alpha * depth * tw * (phase == .paused ? 0.72 : 1.0)
                size = p.size * (0.80 + 0.26 * front) * (1 + 0.16 * smoothedMic)

            case 1:
                // Outer ring arc.
                let rIdx = Int(p.ring)
                let a = p.angle + ringAngles[rIdx] * p.speed
                var radius = p.radius
                let breathe = 1 + 0.018 * sin(time * 1.4 + Float(rIdx) * 1.3)
                if phase == .speaking { radius *= 1 + 0.028 * sin(time * 5.8 + p.phase) }
                radius *= breathe
                let local = SIMD3<Float>(cos(a) * radius, sin(a) * radius, 0)
                pos3 = simd_mul(ringMatrices[rIdx], local)
                zn = max(-1, min(1, pos3.z / max(radius, 0.001)))
                let front = 0.5 + 0.5 * zn
                twinkle = 0.68 + 0.32 * sin(time * p.twinkleSpeed + p.phase * 2.6)
                let gap = 0.28 + 0.72 * powf(max(0, 0.5 + 0.5 * sin(a * 2.0 + Float(rIdx) * 1.9 + p.phase * 2.7)), 1.7)
                col = mix(glowRGB, highlightRGB, 0.18 + 0.34 * p.tint + 0.30 * front)
                let ringBoost: Float = phase == .thinking ? 1.28 : phase == .speaking ? 1.16 : 1.0
                alpha = p.alpha * (0.42 + 0.58 * front) * gap * (0.72 + 0.28 * max(0, twinkle)) * ringBoost
                size = p.size * (0.84 + 0.24 * front) * (1 + 0.12 * sin(time * 2.1 + p.phase))

            case 3:
                // Swirling core.
                var radius = p.radius
                if phase == .thinking {
                    radius *= 0.86 + 0.07 * sin(time * 3.2 + p.phase)
                } else if phase == .speaking {
                    radius *= 1 + 0.14 * sin(time * 6.0 + p.phase)
                } else {
                    radius *= 1 + 0.10 * sin(time * 0.9 + p.phase)
                }
                let a = p.angle + ringAngles[3] * p.speed
                let local = SIMD3<Float>(cos(a) * radius, sin(a * 1.13 + p.phase) * radius * 0.68, sin(a + p.phase) * radius * 0.32)
                pos3 = simd_mul(ringMatrices[3], local)
                zn = 0
                twinkle = 0.70 + 0.30 * sin(time * p.twinkleSpeed * 1.4 + p.phase * 2.2)
                col = mix(highlightRGB, glowRGB, 0.12 + 0.26 * p.tint)
                let coreBoost: Float = phase == .thinking ? 1.22 : phase == .speaking ? 1.12 : 0.92
                alpha = p.alpha * (0.72 + 0.28 * max(0, twinkle)) * coreBoost
                size = p.size * (1 + 0.18 * sin(time * 3.0 + p.phase)) * (phase == .thinking ? 1.15 : 1.0)
                skipCursor = true

            default:
                // Dust in the halo.
                let dir = simd_mul(dustRot, p.dir)
                let radius = p.radius * (1 + 0.035 * sin(time * 0.7 + p.phase * 2.0)) + p.scatter * scatterFactor
                pos3 = dir * radius
                zn = max(-1, min(1, dir.z))
                twinkle = 0.5 + 0.5 * sin(time * p.twinkleSpeed + p.phase * 2.1)
                let front = 0.5 + 0.5 * zn
                col = mix(glowRGB, pointRGB, 0.35 + 0.32 * p.tint)
                alpha = p.alpha * (0.45 + 0.55 * max(0, twinkle)) * (0.42 + 0.58 * front)
                size = p.size * (0.82 + 0.30 * front)
            }

            var ndc = SIMD2<Float>(pos3.x, pos3.y)
            if cursorActive && !skipCursor {
                let delta = ndc - cursor
                let dist = simd_length(delta)
                if dist < cursorRadius {
                    let falloff = 1 - dist / cursorRadius
                    let push = falloff * falloff * 0.052
                    if dist > 0.0001 { ndc += (delta / dist) * push }
                    alpha *= 1 + 0.36 * falloff
                    size *= 1 + 0.22 * falloff
                }
            }
            let lengthN = simd_length(ndc)
            if lengthN > maxNdcRadius {
                ndc *= maxNdcRadius / lengthN
            }

            let finalAlpha = max(0, min(1, alpha))
            gpuParticles[i] = ParticleGPU(
                pos: ndc,
                size: size,
                pad: 0,
                color: SIMD4<Float>(col.x, col.y, col.z, 1) * finalAlpha
            )
        }

        // Upload particles.
        if let buffer = particleBuffer {
            let bytes = gpuParticles.count * MemoryLayout<ParticleGPU>.stride
            gpuParticles.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    memcpy(buffer.contents(), base, bytes)
                }
            }
        }
    }

    private func encodeFrame(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }

        let phase = state.phase
        let pulse: Float = phase == .thinking ? 0.85 : phase == .speaking ? 0.65 : 0.3
        var uniforms = Uniforms(
            viewport: SIMD4<Float>(pointScale, time, glow, state.hover),
            geometry: SIMD4<Float>(bodyRadius, glowRadius, max(0.3, state.glowStrength), pulse),
            cursor: SIMD4<Float>(state.cursorNDC.x, state.cursorNDC.y, state.cursorActive ? 1 : 0, 0),
            bodyColor: SIMD4<Float>(bodyRGB, 1),
            pointColor: SIMD4<Float>(pointRGB, 1),
            highlightColor: SIMD4<Float>(highlightRGB, 1),
            glowColor: SIMD4<Float>(glowRGB, 1)
        )
        let length = MemoryLayout<Uniforms>.stride

        encoder.setRenderPipelineState(glowPipeline)
        encoder.setFragmentBytes(&uniforms, length: length, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        encoder.setRenderPipelineState(bodyPipeline)
        encoder.setFragmentBytes(&uniforms, length: length, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        if let buffer = particleBuffer, !gpuParticles.isEmpty {
            encoder.setRenderPipelineState(particlePipeline)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: length, index: 1)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: gpuParticles.count)
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

// MARK: - Deterministic RNG

private struct SeededRNG {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z = z ^ (z >> 31)
        return Float(z >> 40) / Float(1 << 24)
    }
}

// MARK: - Interactive Metal view

final class OrbMetalView: MTKView {
    var onClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragMoved: ((NSPoint) -> Void)?
    var onDragEnded: ((NSPoint) -> Void)?
    var onRightClick: ((NSEvent) -> Void)?

    private var renderer: OrbRenderer?
    private var baseState = OrbRenderState()
    private var hover: Float = 0
    private var cursorActive = false
    private var cursorNDC = SIMD2<Float>.zero
    private var trackingArea: NSTrackingArea?
    private var mouseDownScreenPoint: NSPoint?
    private var windowOriginAtMouseDown: NSPoint?
    private var isDragging = false

    init(frame: NSRect) {
        let device = MTLCreateSystemDefaultDevice()
        super.init(frame: frame, device: device)
        configure()
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    private func configure() {
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        framebufferOnly = true
        preferredFramesPerSecond = 60
        enableSetNeedsDisplay = false
        isPaused = false
        autoResizeDrawable = true
        if let device, let renderer = OrbRenderer(device: device, pixelFormat: .bgra8Unorm) {
            self.renderer = renderer
            delegate = renderer
            renderer.state = baseState
            Log.info("Metal orb renderer ready on \(device.name)")
        } else {
            Log.error("Metal orb renderer unavailable")
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    func apply(state: OrbRenderState) {
        baseState = state
        pushState()
    }

    private func pushState() {
        var s = baseState
        s.hover = hover
        s.cursorActive = cursorActive
        s.cursorNDC = cursorNDC
        renderer?.state = s
        baseState.hover = hover
        baseState.cursorActive = cursorActive
        baseState.cursorNDC = cursorNDC
    }

    // MARK: Tracking

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect]
        let area = NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hover = 1
        cursorActive = true
        updateCursor(event)
        pushState()
    }

    override func mouseMoved(with event: NSEvent) {
        hover = 1
        cursorActive = true
        updateCursor(event)
        pushState()
    }

    override func mouseExited(with event: NSEvent) {
        hover = 0
        cursorActive = false
        pushState()
    }

    private func updateCursor(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.width > 0, bounds.height > 0 else { return }
        let x = Float(point.x / bounds.width * 2 - 1)
        let y = Float(point.y / bounds.height * 2 - 1)
        cursorNDC = SIMD2<Float>(x, y)
    }

    // MARK: Mouse / drag

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount >= 2 {
            mouseDownScreenPoint = nil
            windowOriginAtMouseDown = nil
            isDragging = false
            onDoubleClick?()
            return
        }
        mouseDownScreenPoint = NSEvent.mouseLocation
        windowOriginAtMouseDown = window.frame.origin
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let start = mouseDownScreenPoint, let origin = windowOriginAtMouseDown else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - start.x
        let dy = now.y - start.y
        if !isDragging && hypot(dx, dy) > 3 {
            isDragging = true
            NSCursor.closedHand.push()
            onDragBegan?()
        }
        if isDragging {
            window.setFrameOrigin(NSPoint(x: origin.x + dx, y: origin.y + dy))
            onDragMoved?(window.frame.origin)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isDragging {
            NSCursor.pop()
            isDragging = false
            onDragEnded?(window?.frame.origin ?? .zero)
        } else if mouseDownScreenPoint != nil {
            onClick?()
        }
        mouseDownScreenPoint = nil
        windowOriginAtMouseDown = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?(event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .openHand)
    }
}

// MARK: - SwiftUI preview wrapper

struct OrbPreviewView: NSViewRepresentable {
    var palette: Palette
    var glowStrength: Double
    var particleCount: Int

    func makeNSView(context: Context) -> OrbMetalView {
        let view = OrbMetalView(frame: NSRect(x: 0, y: 0, width: 140, height: 140))
        view.apply(state: OrbRenderState(
            phase: .listening,
            micLevel: 0,
            palette: palette,
            glowStrength: Float(glowStrength),
            particleCount: min(1100, particleCount)
        ))
        return view
    }

    func updateNSView(_ nsView: OrbMetalView, context: Context) {
        nsView.apply(state: OrbRenderState(
            phase: .listening,
            micLevel: 0,
            palette: palette,
            glowStrength: Float(glowStrength),
            particleCount: min(1100, particleCount)
        ))
    }
}
