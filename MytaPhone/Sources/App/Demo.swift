import UIKit

/// Try without glasses: everything works on sample data, nothing touches Bluetooth, Wi-Fi or Photos.
extension MytaModel {
    func startDemo() {
        demo = true
        showWelcome = false
        battery = "80%"
        phase = .idle
        message = ""
        detail = ""
    }

    func leaveDemo() {
        activeTask?.cancel()
        activeTask = nil
        demo = false
        for url in files where url.lastPathComponent.hasPrefix(Self.demoPrefix) {
            try? FileManager.default.removeItem(at: url)
        }
        refreshFiles()
        battery = nil
        phase = .idle
        message = ""
        detail = ""
        progress = nil
        showWelcome = !ownsGlasses
    }

    /// Back to the welcome screen, to set up other glasses or try the demo.
    func openWelcome() {
        if demo { leaveDemo() }
        guard activeTask == nil else { return }
        phase = .idle
        message = ""
        detail = ""
        showWelcome = true
    }

    static let demoPrefix = "demo-"

    /// A pretend import: a few sample photos arrive one by one.
    func demoImport() {
        phase = .working
        message = "Importing"
        detail = ""
        progress = 0
        activeTask = Task {
            defer { activeTask = nil }
            let count = Self.demoScenes.count
            for i in 0..<count {
                try? await Task.sleep(nanoseconds: 700_000_000)
                if Task.isCancelled { return }
                let url = recentDir.appendingPathComponent("\(Self.demoPrefix)\(UUID().uuidString.prefix(8)).jpg")
                try? Self.demoPhoto(i).jpegData(compressionQuality: 0.85)?.write(to: url)
                refreshFiles()
                progress = Double(i + 1) / Double(count)
                detail = "\(i + 1) of \(count)"
            }
            phase = .done
            message = "Imported \(count) files"
            detail = ""
            progress = nil
        }
    }

    /// Sky, sun and ground colours for each sample.
    private static let demoScenes: [(UIColor, UIColor, UIColor)] = [
        (.systemOrange, .systemPink, .systemIndigo),
        (.systemTeal, .white, .systemGreen),
        (.systemPurple, .systemYellow, .black),
        (.systemBlue, .white, .systemBrown),
    ]

    private static func demoPhoto(_ i: Int) -> UIImage {
        let (sky, sun, ground) = demoScenes[i % demoScenes.count]
        let size = CGSize(width: 900, height: 1200)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let c = ctx.cgContext
            let colors = [sky.cgColor, sky.withAlphaComponent(0.5).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: size.height * 0.7), options: [])
            }
            sun.setFill()
            c.fillEllipse(in: CGRect(x: 520 - CGFloat(i * 90), y: 260 + CGFloat(i * 40), width: 220, height: 220))
            ground.setFill()
            let hill = UIBezierPath()
            hill.move(to: CGPoint(x: 0, y: 820))
            hill.addQuadCurve(to: CGPoint(x: size.width, y: 760 + CGFloat(i * 30)), controlPoint: CGPoint(x: 400, y: 640))
            hill.addLine(to: CGPoint(x: size.width, y: size.height))
            hill.addLine(to: CGPoint(x: 0, y: size.height))
            hill.close()
            hill.fill()
        }
    }
}
