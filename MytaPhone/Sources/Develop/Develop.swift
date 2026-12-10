import AVFoundation
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum DevelopedMedia: Sendable {
    case photo(URL)
    case livePhoto(photo: URL, video: URL)
    case video(URL)

    public var primaryURL: URL {
        switch self {
        case .photo(let url): return url
        case .livePhoto(let photo, _): return photo
        case .video(let url): return url
        }
    }

    public var allURLs: [URL] {
        switch self {
        case .photo(let url): return [url]
        case .livePhoto(let photo, let video): return [photo, video]
        case .video(let url): return [url]
        }
    }
}

public enum Develop {
    public struct Meta: Decodable {
        public let type: String
        public let takenAt: Double?
        public let landscape: Bool
        public let steadiness: Int
        public let name: String
    }

    public struct Oops: Error, CustomStringConvertible {
        public let description: String
        public init(_ d: String) { description = d }
    }

    public static func process(
        captureDir dir: URL,
        outDir: URL,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> DevelopedMedia {
        guard let metaData = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
              let meta = try? JSONDecoder().decode(Meta.self, from: metaData) else {
            throw Oops("no meta.json in \(dir.path)")
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        guard let main = files.first(where: { $0.deletingPathExtension().lastPathComponent == "main" }) else {
            throw Oops("no main file")
        }
        let motion = files.first { $0.lastPathComponent == "motion.mp4" }
        let takenAt = meta.takenAt.map { Date(timeIntervalSince1970: $0 / 1000) }

        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        switch meta.type {
        case "VIDEO":
            let dest = unique(meta.name, "mp4", in: outDir)
            let asset = AVURLAsset(url: main)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw Oops("no video track")
            }
            let size = try await track.load(.naturalSize)
            let turned = try await track.load(.preferredTransform) != .identity
            let (w, h) = (Int(size.width), Int(size.height))
            let cut = meta.landscape && w < h && !turned
            // Upstream: the glasses steady their 1512x2016 videos themselves; the rest come shaking.
            let steady = !turned && !(min(w, h) == 1512 && max(w, h) == 2016)
            let times = try frameTimes(asset, track)
            let p = (cut || steady) ? plan(
                width: w,
                height: h,
                frameCount: times.count,
                imu: readImu(dir.appendingPathComponent("imu.bin")),
                frames: readFrames(dir.appendingPathComponent("frames.bin")),
                strength: meta.steadiness,
                steady: steady,
                landscape: cut
            ) : nil
            if let p {
                let tags = [p.steadied ? "steadying" : nil, cut ? "landscape" : nil].compactMap { $0 }.joined(separator: ", ")
                log("Finishing \(meta.name) (\(tags))")
                let temp = outDir.appendingPathComponent(".\(meta.name).part.mp4")
                try? FileManager.default.removeItem(at: temp)
                do {
                    try await writeVideo(main, to: temp, plan: p, times: times, log: log)
                    try FileManager.default.moveItem(at: temp, to: dest)
                } catch {
                    try? FileManager.default.removeItem(at: temp)
                    throw error
                }
            } else {
                try FileManager.default.copyItem(at: main, to: dest)
            }
            stamp(dest, date: takenAt)
            log("  saved \(dest.lastPathComponent) (\(sizeWords(dest)))")
            return .video(dest)

        case "LIVE" where motion != nil:
            let identifier = UUID().uuidString
            let photo = unique(meta.name, "jpg", in: outDir)
            let clip = photo.deletingPathExtension().appendingPathExtension("mov")
            try writePhoto(main, to: photo, landscape: meta.landscape, identifier: identifier)
            try await writeLiveClip(motion!, to: clip, identifier: identifier)
            stamp(photo, date: takenAt)
            stamp(clip, date: takenAt)
            log("  saved \(photo.lastPathComponent) (live photo)")
            return .livePhoto(photo: photo, video: clip)

        default:
            let photo = unique(meta.name, "jpg", in: outDir)
            try writePhoto(main, to: photo, landscape: meta.landscape, identifier: nil)
            stamp(photo, date: takenAt)
            log("  saved \(photo.lastPathComponent) (\(sizeWords(photo)))")
            return .photo(photo)
        }
    }

    private static func unique(_ base: String, _ ext: String, in outDir: URL) -> URL {
        var url = outDir.appendingPathComponent("\(base).\(ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = outDir.appendingPathComponent("\(base)_\(n).\(ext)")
            n += 1
        }
        return url
    }

    private static func stamp(_ url: URL, date: Date?) {
        guard let date else { return }
        try? FileManager.default.setAttributes([.modificationDate: date, .creationDate: date], ofItemAtPath: url.path)
    }

    private static func sizeWords(_ url: URL) -> String {
        let n = Double((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
        return n >= 1_048_576 ? String(format: "%.1f MB", n / 1_048_576) : String(format: "%.0f KB", n / 1024)
    }

    private static func pump(_ input: AVAssetWriterInput, _ step: @escaping @Sendable () -> Bool) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let queue = DispatchQueue(label: "com.myta.develop.pump")
            var finished = false
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData && !finished {
                    if !step() {
                        finished = true
                        input.markAsFinished()
                        done.resume()
                    }
                }
            }
        }
    }

    private static func copying(_ output: AVAssetReaderTrackOutput, _ input: AVAssetWriterInput) -> @Sendable () -> Bool {
        {
            if let s = output.copyNextSampleBuffer() {
                input.append(s)
                return true
            }
            return false
        }
    }

    // MARK: - Photos

    static func writePhoto(_ source: URL, to dest: URL, landscape: Bool, identifier: String?) throws {
        guard let src = CGImageSourceCreateWithURL(source as CFURL, nil),
              var props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else {
            throw Oops("cannot read the photo")
        }
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(w, h),
        ]
        guard var image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else {
            throw Oops("cannot decode the photo")
        }
        if landscape && image.height > image.width {
            let band = image.width * 3 / 4
            image = image.cropping(to: CGRect(x: 0, y: (image.height - band) / 2, width: image.width, height: band)) ?? image
        }
        props[kCGImagePropertyOrientation] = 1
        props[kCGImagePropertyPixelWidth] = image.width
        props[kCGImagePropertyPixelHeight] = image.height
        var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        tiff[kCGImagePropertyTIFFOrientation] = 1
        props[kCGImagePropertyTIFFDictionary] = tiff
        var exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        exif[kCGImagePropertyExifPixelXDimension] = image.width
        exif[kCGImagePropertyExifPixelYDimension] = image.height
        props[kCGImagePropertyExifDictionary] = exif
        if let identifier { props[kCGImagePropertyMakerAppleDictionary] = ["17": identifier] }
        props[kCGImageDestinationLossyCompressionQuality] = 0.92
        guard let out = CGImageDestinationCreateWithURL(dest as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw Oops("cannot write the JPEG")
        }
        CGImageDestinationAddImage(out, image, props as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw Oops("cannot write the JPEG") }
    }

    static func writeLiveClip(_ source: URL, to dest: URL, identifier: String) async throws {
        let asset = AVURLAsset(url: source)
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: dest, fileType: .mov)
        let id = AVMutableMetadataItem()
        id.keySpace = .quickTimeMetadata
        id.key = "com.apple.quicktime.content.identifier" as NSString
        id.value = identifier as NSString
        id.dataType = "com.apple.metadata.datatype.UTF-8"
        writer.metadata = [id]

        var pairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        for track in try await asset.load(.tracks) where track.mediaType == .video || track.mediaType == .audio {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            let hint = try await track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: hint)
            if track.mediaType == .video { input.transform = try await track.load(.preferredTransform) }
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            pairs.append((output, input))
        }
        let spec: [CFString: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: "com.apple.metadata.datatype.int8",
        ]
        var desc: CMFormatDescription?
        CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [spec] as CFArray,
            formatDescriptionOut: &desc
        )
        let stillInput = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: desc)
        let stillAdaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: stillInput)
        writer.add(stillInput)

        guard reader.startReading(), writer.startWriting() else {
            throw Oops(writer.error?.localizedDescription ?? "cannot copy the clip")
        }
        writer.startSession(atSourceTime: .zero)
        let duration = try await asset.load(.duration)
        let still = AVMutableMetadataItem()
        still.key = "com.apple.quicktime.still-image-time" as NSString
        still.keySpace = AVMetadataKeySpace(rawValue: "mdta")
        still.value = 0 as NSNumber
        still.dataType = "com.apple.metadata.datatype.int8"
        stillAdaptor.append(AVTimedMetadataGroup(
            items: [still],
            timeRange: CMTimeRange(start: CMTimeMultiplyByFloat64(duration, multiplier: 0.5), duration: CMTime(value: 1, timescale: 100))
        ))
        stillInput.markAsFinished()

        await withTaskGroup(of: Void.self) { group in
            for (output, input) in pairs {
                group.addTask { await pump(input, copying(output, input)) }
            }
        }
        await writer.finishWriting()
        if writer.status != .completed {
            throw Oops(writer.error?.localizedDescription ?? "cannot write the clip")
        }
    }

    // MARK: - Motion logs

    struct Imu { let t: Int64; let gx, gy, gz: Double }
    struct FrameRec { let t: Int64; let exposure: Int64 }

    private static func records(_ url: URL, _ magic: String, _ size: Int) -> Data? {
        guard let data = try? Data(contentsOf: url), data.count >= 4,
              String(data: data.prefix(2), encoding: .ascii) == magic,
              (data.count - 4) % size == 0 else { return nil }
        return data
    }

    private static func readImu(_ url: URL) -> [Imu]? {
        guard let b = records(url, "SI", 38) else { return nil }
        return (0..<(b.count - 4) / 38).map { i in
            let o = 4 + i * 38
            return Imu(t: b.devLe(o + 2, Int64.self), gx: b.devF32(o + 22), gy: b.devF32(o + 26), gz: b.devF32(o + 30))
        }
    }

    private static func readFrames(_ url: URL) -> [FrameRec]? {
        guard let b = records(url, "SF", 18) else { return nil }
        return (0..<(b.count - 4) / 18).map { i in
            let o = 4 + i * 18
            return FrameRec(t: b.devLe(o + 2, Int64.self), exposure: b.devLe(o + 10, Int64.self))
        }
    }

    // MARK: - Stabilization

    typealias Q = [Double]

    private static func mul(_ a: Q, _ b: Q) -> Q {
        [
            a[0] * b[0] - a[1] * b[1] - a[2] * b[2] - a[3] * b[3],
            a[0] * b[1] + a[1] * b[0] + a[2] * b[3] - a[3] * b[2],
            a[0] * b[2] - a[1] * b[3] + a[2] * b[0] + a[3] * b[1],
            a[0] * b[3] + a[1] * b[2] - a[2] * b[1] + a[3] * b[0],
        ]
    }
    private static func conj(_ q: Q) -> Q { [q[0], -q[1], -q[2], -q[3]] }
    private static func norm(_ q: Q) -> Q { let n = sqrt(q.reduce(0) { $0 + $1 * $1 }); return q.map { $0 / n } }
    private static func aligned(_ r: Q, _ q: Q) -> Q { zip(r, q).reduce(0) { $0 + $1.0 * $1.1 } < 0 ? q.map { -$0 } : q }
    private static func scaled(_ r: [Double], _ s: Double) -> [Double] { r.map { $0 * s } }

    private static func quat(_ r: [Double]) -> Q {
        let a = sqrt(r[0] * r[0] + r[1] * r[1] + r[2] * r[2])
        if a < 1e-12 { return [1, r[0] / 2, r[1] / 2, r[2] / 2] }
        let s = sin(a / 2) / a
        return [cos(a / 2), r[0] * s, r[1] * s, r[2] * s]
    }

    private static func vec(_ q: Q) -> [Double] {
        let p = q[0] < 0 ? q.map { -$0 } : q
        let v = sqrt(p[1] * p[1] + p[2] * p[2] + p[3] * p[3])
        if v < 1e-12 { return [2 * p[1], 2 * p[2], 2 * p[3]] }
        let a = 2 * atan2(v, p[0])
        return [p[1] / v * a, p[2] / v * a, p[3] / v * a]
    }

    private static func rotation(_ r: [Double]) -> [[Double]] {
        let q = quat(r)
        let (w, x, y, z) = (q[0], q[1], q[2], q[3])
        return [
            [1 - 2 * (y * y + z * z), 2 * (x * y - w * z), 2 * (x * z + w * y)],
            [2 * (x * y + w * z), 1 - 2 * (x * x + z * z), 2 * (y * z - w * x)],
            [2 * (x * z - w * y), 2 * (y * z + w * x), 1 - 2 * (x * x + y * y)],
        ]
    }

    struct Geometry {
        let w, h, ow, oh, f: Double

        func matrix(_ r: [Double]) -> [[Double]] {
            let m = rotation(r)
            var a = Array(repeating: [0.0, 0, 0], count: 3)
            for row in 0..<3 {
                a[row][0] = m[row][0] / f
                a[row][1] = m[row][1] / f
                a[row][2] = m[row][2] - m[row][0] * ow / 2 / f - m[row][1] * oh / 2 / f
            }
            let k: [[Double]] = [[f, 0, w / 2], [0, f, h / 2], [0, 0, 1]]
            var out = Array(repeating: [0.0, 0, 0], count: 3)
            for row in 0..<3 {
                for col in 0..<3 {
                    let x = k[row][0] * a[0][col]
                    let y = k[row][1] * a[1][col]
                    let z = k[row][2] * a[2][col]
                    out[row][col] = x + y + z
                }
            }
            return out
        }

        func covered(_ r: [Double]) -> Bool {
            let m = matrix(r)
            for x in [0, ow / 2, ow] {
                for y in [0, oh / 2, oh] {
                    let z = m[2][0] * x + m[2][1] * y + m[2][2]
                    if z <= 0 { return false }
                    let u = (m[0][0] * x + m[0][1] * y + m[0][2]) / z
                    let v = (m[1][0] * x + m[1][1] * y + m[1][2]) / z
                    if u < 0 || u > w || v < 0 || v > h { return false }
                }
            }
            return true
        }
    }

    struct Plan {
        let ow: Int, oh: Int
        let matrices: [[[Double]]]
        let steadied: Bool
    }

    private static func even(_ v: Double) -> Int { Int(v) / 2 * 2 }

    static func plan(
        width: Int,
        height: Int,
        frameCount: Int,
        imu: [Imu]?,
        frames: [FrameRec]?,
        strength: Int,
        steady: Bool,
        landscape: Bool
    ) -> Plan? {
        var path: [Q]? = nil
        var fps = 30.0
        if steady, let imu, imu.count > 1, let frames, frames.count == frameCount, frames.count > 2 {
            var q: [Q] = [[1, 0, 0, 0]]
            for k in 1..<imu.count {
                let dt = Double(imu[k].t - imu[k - 1].t) / 1e9
                let a = imu[k - 1], b = imu[k]
                let step = [(a.gx + b.gx) / 2 * dt, -(a.gy + b.gy) / 2 * dt, -(a.gz + b.gz) / 2 * dt]
                q.append(norm(mul(q[k - 1], quat(step))))
            }
            let times = imu.map(\.t)
            path = frames.map { fr in
                let t = fr.t + fr.exposure / 2 + 10_000_000
                var lo = 0, hi = times.count
                while lo < hi { let mid = (lo + hi) / 2; if times[mid] < t { lo = mid + 1 } else { hi = mid } }
                let i = min(max(lo, 1), times.count - 1)
                let share = min(max(Double(t - times[i - 1]) / Double(max(times[i] - times[i - 1], 1)), 0), 1)
                let next = aligned(q[i - 1], q[i])
                return norm((0..<4).map { q[i - 1][$0] * (1 - share) + next[$0] * share })
            }
            let span = Double(max(frames.last!.t - frames.first!.t, 1))
            fps = Double(frames.count - 1) / (span / 1e9)
        }
        if path == nil && !landscape { return nil }
        let (keep, sigmaSeconds): (Double, Double) = path == nil ? (1, 0) : (strength == 1 ? (0.8, 0.3) : strength == 3 ? (0.9, 0.12) : (0.85, 0.2))
        let ow = even(Double(width) * keep)
        let oh = landscape ? even(Double(ow) * 3 / 4) : even(Double(height) * keep)
        let g = Geometry(w: Double(width), h: Double(height), ow: Double(ow), oh: Double(oh), f: 0.78125 * Double(width))
        guard let at = path else { return Plan(ow: ow, oh: oh, matrices: [g.matrix([0, 0, 0])], steadied: false) }

        func smooth(_ qs: [Q], _ sigma: Double) -> [Q] {
            let reach = Int(3 * sigma)
            let weights = (0...(2 * reach)).map { exp(-Double(($0 - reach) * ($0 - reach)) / (2 * sigma * sigma)) }
            return (0..<qs.count).map { i in
                var sum = [0.0, 0, 0, 0]
                for k in -reach...reach {
                    let q = aligned(qs[i], qs[min(max(i + k, 0), qs.count - 1)])
                    for c in 0..<4 { sum[c] += weights[k + reach] * q[c] }
                }
                return norm(sum)
            }
        }
        func turn(_ i: Int, _ p: [Q]) -> [Double] { vec(mul(conj(at[i]), p[i])) }
        func largest(_ ok: (Double) -> Bool) -> Double {
            if ok(1) { return 1 }
            var lo = 0.0, hi = 1.0
            for _ in 0..<12 { let mid = (lo + hi) / 2; if ok(mid) { lo = mid } else { hi = mid } }
            return lo
        }
        func fit(_ r: [Double]) -> Double { largest { g.covered(scaled(r, $0)) } }

        let sigma = max(sigmaSeconds * fps, 1)
        var p = smooth(at, sigma)
        var turns: [[Double]]? = nil
        for _ in 0..<8 {
            let fits = (0..<at.count).map { fit(turn($0, p)) }
            if fits.allSatisfy({ $0 >= 1 }) { turns = (0..<at.count).map { turn($0, p) }; break }
            p = smooth((0..<at.count).map { norm(mul(at[$0], quat(scaled(turn($0, p), fits[$0])))) }, max(sigma / 4, 1))
        }
        let final = turns ?? (0..<at.count).map { i in let t = turn(i, p); return scaled(t, fit(t)) }
        return Plan(ow: ow, oh: oh, matrices: final.map(g.matrix), steadied: true)
    }

    private static func invert(_ m: [[Double]]) -> [[Double]] {
        let a = m[0][0], b = m[0][1], c = m[0][2], d = m[1][0], e = m[1][1], f = m[1][2], g = m[2][0], h = m[2][1], i = m[2][2]
        let A = e * i - f * h, B = -(d * i - f * g), C = d * h - e * g
        let det = a * A + b * B + c * C
        return [
            [A / det, -(b * i - c * h) / det, (b * f - c * e) / det],
            [B / det, (a * i - c * g) / det, -(a * f - c * d) / det],
            [C / det, -(a * h - b * g) / det, (a * e - b * d) / det],
        ]
    }

    // MARK: - Videos

    static func frameTimes(_ asset: AVAsset, _ track: AVAssetTrack) throws -> [CMTime] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var times: [CMTime] = []
        while let s = output.copyNextSampleBuffer() {
            if CMSampleBufferGetNumSamples(s) > 0 { times.append(CMSampleBufferGetPresentationTimeStamp(s)) }
        }
        return times.sorted { CMTimeCompare($0, $1) < 0 }
    }

    static func writeVideo(
        _ source: URL,
        to dest: URL,
        plan: Plan,
        times: [CMTime],
        log: @escaping @Sendable (String) -> Void
    ) async throws {
        let asset = AVURLAsset(url: source)
        let video = try await asset.loadTracks(withMediaType: .video)[0]
        let size = try await video.load(.naturalSize)
        let rate = try await video.load(.estimatedDataRate)
        let reader = try AVAssetReader(asset: asset)
        let decoded = AVAssetReaderTrackOutput(track: video, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        decoded.alwaysCopiesSampleData = false
        reader.add(decoded)
        let writer = try AVAssetWriter(outputURL: dest, fileType: .mp4)
        let share = Double(plan.ow * plan.oh) / Double(size.width * size.height)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: plan.ow,
            AVVideoHeightKey: plan.oh,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(Int(Double(rate) * share), 4_000_000)],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: plan.ow,
            kCVPixelBufferHeightKey as String: plan.oh,
        ])
        writer.add(input)
        var audio: (AVAssetReaderTrackOutput, AVAssetWriterInput)?
        if let track = try await asset.loadTracks(withMediaType: .audio).first {
            let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(out)
            let hint = try await track.load(.formatDescriptions).first
            let inp = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: hint)
            inp.expectsMediaDataInRealTime = false
            writer.add(inp)
            audio = (out, inp)
        }
        guard reader.startReading(), writer.startWriting() else {
            throw Oops(writer.error?.localizedDescription ?? reader.error?.localizedDescription ?? "cannot start")
        }
        writer.startSession(atSourceTime: times.first ?? .zero)

        let context = CIContext(options: [.workingColorSpace: NSNull()])
        let ow = Double(plan.ow), oh = Double(plan.oh)
        let w = Double(size.width), h = Double(size.height)
        let inverses = plan.matrices.map(invert)
        let seconds = times.map(\.seconds)

        func index(_ t: Double) -> Int {
            if inverses.count == 1 { return 0 }
            var lo = 0, hi = seconds.count - 1
            while lo < hi { let mid = (lo + hi) / 2; if seconds[mid] < t - 1e-6 { lo = mid + 1 } else { hi = mid } }
            return min(lo, inverses.count - 1)
        }
        func place(_ m: [[Double]], _ u: Double, _ v: Double) -> CIVector {
            let z = m[2][0] * u + m[2][1] * v + m[2][2]
            let x = (m[0][0] * u + m[0][1] * v + m[0][2]) / z
            let y = (m[1][0] * u + m[1][1] * v + m[1][2]) / z
            return CIVector(x: x, y: oh - y)
        }

        let lock = NSLock()
        var count = 0
        var failure: Error?
        let frames: @Sendable () -> Bool = {
            guard let sample = decoded.copyNextSampleBuffer() else { return false }
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { return true }
            let t = CMSampleBufferGetPresentationTimeStamp(sample)
            let m = inverses[index(t.seconds)]
            let warp = CIFilter(name: "CIPerspectiveTransform")!
            warp.setValue(CIImage(cvPixelBuffer: pixels), forKey: kCIInputImageKey)
            warp.setValue(place(m, 0, 0), forKey: "inputTopLeft")
            warp.setValue(place(m, w, 0), forKey: "inputTopRight")
            warp.setValue(place(m, w, h), forKey: "inputBottomRight")
            warp.setValue(place(m, 0, h), forKey: "inputBottomLeft")
            let frame = warp.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: ow, height: oh))
            var out: CVPixelBuffer?
            if let pool = adaptor.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) }
            guard let out else {
                lock.withLock { failure = Oops("no pixel buffer") }
                return false
            }
            context.render(frame, to: out, bounds: CGRect(x: 0, y: 0, width: ow, height: oh), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            adaptor.append(out, withPresentationTime: t)
            let c = lock.withLock { count += 1; return count }
            if c % 30 == 0 {
                log("  \(Int(Double(c) / Double(max(times.count, 1)) * 100))% finished")
            }
            return true
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await pump(input, frames) }
            if let (out, inp) = audio { group.addTask { await pump(inp, copying(out, inp)) } }
        }
        if let err = lock.withLock({ failure }) { throw err }
        await writer.finishWriting()
        if writer.status != .completed {
            throw Oops(writer.error?.localizedDescription ?? "cannot write the video")
        }
    }
}

private extension Data {
    func devLe<T: FixedWidthInteger>(_ o: Int, _: T.Type) -> T {
        withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: o, as: T.self)) }
    }

    func devF32(_ o: Int) -> Double {
        Double(Float(bitPattern: devLe(o, UInt32.self)))
    }
}
