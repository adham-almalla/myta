import SwiftUI
import UIKit

extension Font {
    /// Bricolage Grotesque: a grotesque like the system font, with ink traps and a bit of attitude.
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
    static let tile: UIImage = {
        let side = 160
        var px = [UInt8](repeating: 0, count: side * side)
        var rng = SystemRandomNumberGenerator()
        for i in 0..<px.count {
            // Sum of three uniforms: soft, gaussian-ish grain.
            let v = (Int(UInt8.random(in: 0...255, using: &rng)) + Int(UInt8.random(in: 0...255, using: &rng)) + Int(UInt8.random(in: 0...255, using: &rng))) / 3
            px[i] = UInt8(v)
        }
        let provider = CGDataProvider(data: Data(px) as CFData)!
        let cg = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return UIImage(cgImage: cg, scale: 2, orientation: .up)
    }()
}

/// Film grain over whatever is under it.
struct GrainOverlay: View {
    var opacity: Double = 0.5
    var body: some View {
        Image(uiImage: Grain.tile)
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
                // The colour lives in the middle half; the rest is room for the blur to fade out, so it never meets an edge.
                let w = geo.size.width * 0.55, h = geo.size.height * 0.55
                // No outline of its own: blobs of different sizes wander, stretch and turn, and the blur melts
                // them into one shape that keeps changing. Black under the grain stays black, so grain only
                // shows where there is colour.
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
                            .opacity(1)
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
