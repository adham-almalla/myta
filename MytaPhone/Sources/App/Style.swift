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

/// The glow behind the glasses: slow drifting colour blobs, blurred into a gradient, with grain on top.
struct GrainGlow: View {
    let palette: [Color]
    var dim = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack {
                    ForEach(Array(palette.enumerated()), id: \.offset) { i, color in
                        let phase = Double(i) * 2.1
                        Ellipse()
                            .fill(color)
                            .frame(width: w * 0.62, height: h * 0.52)
                            .offset(x: cos(t * 0.35 + phase) * w * 0.17,
                                    y: sin(t * 0.27 + phase * 1.3) * h * 0.13)
                            .blendMode(i == 0 ? .normal : .plusLighter)
                            .opacity(i == 0 ? 1 : 0.62)
                    }
                }
                .frame(width: w, height: h)
                .blur(radius: w * 0.11)
                .overlay(GrainOverlay(opacity: 0.85))
                .mask(
                    RadialGradient(colors: [.white, .white.opacity(0.85), .clear], center: .center,
                                   startRadius: 0, endRadius: min(w, h) * 0.5)
                )
            }
        }
        .opacity(dim ? 0.45 : 1)
        .animation(.easeInOut(duration: 0.8), value: dim)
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
