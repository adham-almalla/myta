import SwiftUI

/// Your drawing as one shape: smooth curves through the traced outline, lenses cut out.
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

/// The mark as a piece of liquid glass over whatever glows behind it, with light on its top edges and a shadow under it.
struct GlassGlassesMark: View {
    var body: some View {
        let shape = GlassesShape()
        ZStack {
            body3D(shape)
        }
        .aspectRatio(GLASSES_ASPECT, contentMode: .fit)
        .accessibilityLabel("Glasses")
    }

    @ViewBuilder private func body3D(_ shape: GlassesShape) -> some View {
        let glass = Group {
            if #available(iOS 26.0, *) {
                Color.clear.glassEffect(.clear, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
        }
        glass
            // A body to the glass: lighter at the top, a little darker at the bottom.
            .overlay(shape.fill(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.06), .white.opacity(0.0)],
                                               startPoint: .top, endPoint: .bottom)))
            // Inner shadow along the lower edges, as if the glass were thick.
            .overlay(shape.fill(Color.white.opacity(0.02).shadow(.inner(color: .black.opacity(0.25), radius: 2.5, x: 0, y: -2))))
            // Specular rim: bright where light hits the top-left edges.
            .overlay(shape.stroke(LinearGradient(colors: [.white.opacity(0.95), .white.opacity(0.15), .white.opacity(0.5)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.4))
            // Lifted off the background.
            .shadow(color: .black.opacity(0.5), radius: 14, x: 0, y: 12)
            .shadow(color: .black.opacity(0.25), radius: 2, x: 0, y: 2)
    }
}
