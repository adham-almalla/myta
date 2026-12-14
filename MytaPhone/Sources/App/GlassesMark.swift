import SwiftUI

/// Myta's glasses mark as one shape: bold wayfarer frames (lenses cut out) under three signal waves.
struct GlassesShape: Shape {
    func path(in rect: CGRect) -> Path {
        // Design space: x 25...735, y 110...555.
        let w: CGFloat = 710, h: CGFloat = 445
        let s = min(rect.width / w, rect.height / h)
        let ox = rect.minX + (rect.width - w * s) / 2 - 25 * s
        let oy = rect.minY + (rect.height - h * s) / 2 - 110 * s
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
        func m(_ x: CGFloat) -> CGFloat { 760 - x }

        /// A closed polygon with each corner rounded by its own radius.
        func rounded(_ pts: [(CGFloat, CGFloat, CGFloat)]) -> Path {
            var path = Path()
            let a = pts[pts.count - 1], b = pts[0]
            path.move(to: p((a.0 + b.0) / 2, (a.1 + b.1) / 2))
            for i in pts.indices {
                let c = pts[i], n = pts[(i + 1) % pts.count]
                path.addArc(tangent1End: p(c.0, c.1), tangent2End: p(n.0, n.1), radius: c.2 * s)
            }
            path.closeSubpath()
            return path
        }

        let leftOuter = rounded([(40, 335, 10), (352, 335, 20), (330, 548, 90), (80, 548, 95)])
        let leftInner = rounded([(92, 352, 12), (322, 352, 16), (304, 520, 70), (108, 520, 74)])
        let rightOuter = rounded([(m(352), 335, 20), (m(40), 335, 10), (m(80), 548, 95), (m(330), 548, 90)])
        let rightInner = rounded([(m(322), 352, 16), (m(92), 352, 12), (m(108), 520, 74), (m(304), 520, 70)])

        // Brow: one smooth arch across the top, with the hinge ends sticking out.
        var brow = Path()
        brow.move(to: p(30, 342))
        brow.addCurve(to: p(380, 304), control1: p(110, 312), control2: p(250, 302))
        brow.addCurve(to: p(730, 342), control1: p(510, 302), control2: p(650, 312))
        brow.addLine(to: p(732, 366))
        brow.addLine(to: p(28, 366))
        brow.closeSubpath()

        // Bridge: arches up between the lenses.
        var bridge = Path()
        bridge.move(to: p(340, 330))
        bridge.addLine(to: p(420, 330))
        bridge.addLine(to: p(416, 400))
        bridge.addQuadCurve(to: p(344, 400), control: p(380, 352))
        bridge.closeSubpath()

        var frame = leftOuter.union(rightOuter).union(brow).union(bridge)
        frame = frame.subtracting(leftInner).subtracting(rightInner)

        // Three waves above the bridge.
        for r in [CGFloat(38), 86, 136] {
            var arc = Path()
            arc.addArc(center: p(380, 272), radius: r * s, startAngle: .degrees(-148), endAngle: .degrees(-32), clockwise: false)
            frame = frame.union(arc.strokedPath(StrokeStyle(lineWidth: 20 * s, lineCap: .round)))
        }
        return frame
    }
}

/// The mark in one flat colour.
struct GlassesMark: View {
    var color: Color = .white

    var body: some View {
        GlassesShape()
            .fill(color)
            .aspectRatio(710 / 445, contentMode: .fit)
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
        .aspectRatio(710 / 445, contentMode: .fit)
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
