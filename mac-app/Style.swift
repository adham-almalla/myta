// The iPhone app's look on the Mac: Bricolage type, the grainy drifting glow and the glasses mark traced from
// the owner's drawing (its points are shared: ../MytaPhone/Sources/App/GlassesContours.swift).
import AppKit
import SwiftUI

extension Font {
    /// Bricolage Grotesque (as BricolageMyta, in Resources/Fonts, loaded through ATSApplicationFontsPath).
    static func myta(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let face: String
        switch weight {
        case .bold, .heavy, .black: face = "Bold"
        case .semibold: face = "SemiBold"
        case .medium: face = "Medium"
        default: face = "Regular"
        }
        return .custom("BricolageMyta-\(face)", size: size)
    }
}

enum Grain {
    /// A tile of film grain: grey noise around mid-grey, for an overlay blend.
    static let tile: NSImage = {
        let side = 160
        var px = [UInt8](repeating: 0, count: side * side)
        for i in 0..<px.count {
            // Sum of three uniforms: soft, gaussian-ish grain.
            px[i] = UInt8((Int(UInt8.random(in: 0...255)) + Int(UInt8.random(in: 0...255)) + Int(UInt8.random(in: 0...255))) / 3)
        }
        let provider = CGDataProvider(data: Data(px) as CFData)!
        let cg = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return NSImage(cgImage: cg, size: NSSize(width: side / 2, height: side / 2))
    }()
}

/// Film grain over whatever is under it.
struct GrainOverlay: View {
    var opacity: Double = 0.5
    var body: some View {
        Image(nsImage: Grain.tile)
            .resizable(resizingMode: .tile)
            .blendMode(.overlay)
            .opacity(opacity)
            .allowsHitTesting(false)
    }
}

/// The glow's clock: runs slowly at rest and speeds up (smoothly, no jump) while the app works.
final class DriftClock {
    private var phase = 0.0
    private var speed = 0.35
    private var last: Date?

    func tick(_ now: Date, target: Double) -> Double {
        let dt = last.map { min(now.timeIntervalSince($0), 0.1) } ?? 0
        last = now
        speed += (target - speed) * min(1, dt * 1.8)
        phase += dt * speed
        return phase
    }
}

/// The glow behind the glasses: drifting colour blobs, blurred into one fluid gradient, with grain on top.
struct GrainGlow: View {
    let palette: [Color]
    var busy = false
    @State private var clock = DriftClock()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let t = clock.tick(context.date, target: busy ? 2.6 : 0.35)
            GeometryReader { geo in
                let w = geo.size.width * 0.55, h = geo.size.height * 0.55
                let blobs = ZStack {
                    ForEach(Array(palette.enumerated()), id: \.offset) { i, color in
                        let phase = Double(i) * 2.1
                        let size = [0.5, 0.42, 0.36, 0.3][i % 4]
                        Capsule()
                            .fill(color)
                            .frame(width: w * size * (1.25 + 0.35 * sin(t * 0.9 + phase)),
                                   height: h * size * (0.8 + 0.3 * cos(t * 0.7 + phase * 1.7)))
                            .rotationEffect(.radians(t * (0.3 + 0.12 * Double(i)) + phase))
                            .offset(x: cos(t * (0.8 + 0.15 * Double(i)) + phase) * w * 0.2,
                                    y: sin(t * (0.65 + 0.1 * Double(i)) + phase * 1.3) * h * 0.16)
                            .blendMode(i == 0 ? .normal : .plusLighter)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .blur(radius: w * 0.13)
                .saturation(1.7)
                .brightness(0.14)
                // Grain only where there is colour.
                blobs.overlay(GrainOverlay(opacity: 0.55).mask(blobs))
            }
        }
    }
}

extension GrainGlow {
    /// Not imported yet: ember red into orange and a hot magenta.
    static let ember: [Color] = [
        Color(red: 0.86, green: 0.13, blue: 0.20),
        Color(red: 1.00, green: 0.47, blue: 0.12),
        Color(red: 0.72, green: 0.10, blue: 0.48),
        Color(red: 1.00, green: 0.76, blue: 0.35),
    ]
    /// Done: deep green into lime and teal.
    static let fresh: [Color] = [
        Color(red: 0.05, green: 0.55, blue: 0.33),
        Color(red: 0.62, green: 0.93, blue: 0.27),
        Color(red: 0.06, green: 0.70, blue: 0.68),
        Color(red: 0.10, green: 0.38, blue: 0.62),
    ]
}

/// The owner's drawing as one shape: smooth curves through the traced outline, lenses cut out.
struct GlassesShape: Shape {
    func path(in rect: CGRect) -> Path {
        let a = GLASSES_ASPECT
        let w = min(rect.width, rect.height * a), h = w / a
        let ox = rect.minX + (rect.width - w) / 2, oy = rect.minY + (rect.height - h) / 2
        func smooth(_ flat: [CGFloat]) -> Path {
            let pts = stride(from: 0, to: flat.count, by: 2).map { CGPoint(x: ox + flat[$0] * w, y: oy + flat[$0 + 1] * h) }
            var p = Path()
            let n = pts.count
            guard n > 2 else { return p }
            p.move(to: pts[0])
            // Closed Catmull-Rom spline through every traced point.
            for i in 0..<n {
                let p0 = pts[(i - 1 + n) % n], p1 = pts[i], p2 = pts[(i + 1) % n], p3 = pts[(i + 2) % n]
                let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
                let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
                p.addCurve(to: p2, control1: c1, control2: c2)
            }
            p.closeSubpath()
            return p
        }
        var solid = Path(), holes = Path()
        for (hole, flat) in GLASSES_CONTOURS {
            if hole { holes = holes.union(smooth(flat)) } else { solid = solid.union(smooth(flat)) }
        }
        return solid.subtracting(holes)
    }
}

/// The mark in one flat colour.
struct GlassesMark: View {
    var color: Color = .white
    var body: some View {
        GlassesShape()
            .fill(color)
            .aspectRatio(GLASSES_ASPECT, contentMode: .fit)
            .accessibilityLabel("Glasses")
    }
}

/// The mark as a piece of liquid glass over the glow, with light on its top edges and a shadow under it.
struct GlassGlassesMark: View {
    var body: some View {
        let shape = GlassesShape()
        glass(shape)
            .overlay(shape.fill(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.06), .white.opacity(0.0)],
                                               startPoint: .top, endPoint: .bottom)))
            .overlay(shape.fill(Color.white.opacity(0.02).shadow(.inner(color: .black.opacity(0.25), radius: 2.5, x: 0, y: -2))))
            .overlay(shape.stroke(LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.15), .white.opacity(0.5)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.4))
            .shadow(color: .black.opacity(0.5), radius: 14, x: 0, y: 12)
            .shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 2)
            .aspectRatio(GLASSES_ASPECT, contentMode: .fit)
            .accessibilityLabel("Glasses")
    }

    @ViewBuilder private func glass(_ shape: GlassesShape) -> some View {
        if #available(macOS 26.0, *) {
            Color.clear.glassEffect(.clear, in: shape)
        } else {
            shape.fill(.ultraThinMaterial)
        }
    }
}

/// The menu bar icon: the mark in red or green.
@MainActor
func glassesIcon(_ color: NSColor) -> NSImage {
    let renderer = ImageRenderer(content: GlassesMark(color: Color(nsColor: color)).frame(width: 22, height: 13))
    renderer.scale = 2
    let image = renderer.nsImage ?? NSImage()
    image.isTemplate = false
    return image
}
