import AppKit
import OrbKit
@preconcurrency import ScreenCaptureKit
import VideoToolbox
import os

private let log = Logger(subsystem: "ai.anvesx.orb", category: "screen")

/// The screen for a call (mac-screen.md sections 3 to 5): one stream of the display under the pointer, Vision on its
/// latest frame, and Accessibility's view of the front app.
actor MacScreen: ScreenService {
    let stream = ScreenStream()
    let api: @Sendable () -> AgentAPI
    let excluded: @MainActor @Sendable () -> [CGRect]
    var feeding: Task<Void, Never>?
    var seen: Seen?
    var busy: (frame: UInt64, grid: BusyGrid)?
    var document: (url: URL, date: Date?, reading: ScreenReading.Document)?

    init(api: @escaping @Sendable () -> AgentAPI, excluded: @escaping @MainActor @Sendable () -> [CGRect]) {
        self.api = api
        self.excluded = excluded
    }

    func allowed(ask: Bool) async -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        guard ask else { return false }
        _ = CGRequestScreenCaptureAccess()
        return (try? await SCShareableContent.current) != nil
    }

    func feed(_ sink: ScreenSink?) async {
        feeding?.cancel()
        feeding = nil
        guard let sink else { return await stream.stop() }
        Task.detached { ScreenVision.warmUp() }
        feeding = Task {
            while !Task.isCancelled {
                do {
                    try await stream.show(try await ScreenStream.pointerDisplay())
                    if let frame = stream.latest { sink(frame.pixels) }
                } catch {
                    log.error("screen stream: \(error.localizedDescription, privacy: .public)")
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func read() async -> ScreenReading {
        let t0 = Date.now
        async let text = try? ocr(current())
        var (r, url) = await MainActor.run { FrontApp.read() }
        if let url { r.document = documentText(url) }
        if let seen = await text {
            r.screenText = seen.lines.map(\.string).joined(separator: "\n")
        } else {
            r.note = [r.note, "The screen's text is missing: no Screen Recording permission, or no frame yet."]
                .compactMap { $0 }.joined(separator: " ")
        }
        log.debug("read in \(Int(Date.now.timeIntervalSince(t0) * 1000)) ms")
        return r
    }

    func prepare() async {
        guard let frame = try? await current() else { return }
        _ = try? ocr(frame)
    }

    func ground(_ target: Target) async -> Grounded {
        guard let frame = try? await current() else { return .notFound("orb can't see the screen yet.") }
        let (excluded, pointer) = await MainActor.run { (self.excluded(), NSEvent.mouseLocation) }
        let t0 = Date.now
        let grounding = Grounding([
            TextGrounder { try await self.ocr(frame) },
            ElementGrounder(),
            SightGrounder(api: api(), frame: frame),
        ])
        let result = await grounding.ground(target, in: Frame(id: frame.id, displayID: frame.display.id,
                                                              bounds: frame.display.frame, excluded: excluded),
                                            pointer: pointer)
        if case .found(let anchor, let by, _, _) = result {
            log.debug("grounded \(target.kind.rawValue, privacy: .public) by \(by.rawValue, privacy: .public): \(anchor.rects.count) rects \(anchor.rects.map { "\($0.integral)" }.joined(separator: " "), privacy: .public)")
        }
        log.debug("grounded \(target.kind.rawValue, privacy: .public) in \(Int(Date.now.timeIntervalSince(t0) * 1000)) ms")
        return result
    }

    func luma(around rects: [CGRect]) async -> CGFloat? {
        (try? await current())?.luma(around: rects)
    }

    func room() async -> ScreenRoom? {
        guard let frame = try? await current() else { return nil }
        let (excluded, pointer, chrome) = await MainActor.run {
            (self.excluded(), NSEvent.mouseLocation, NSScreen.screens.first { $0.displayID == frame.display.id }?.chrome ?? [])
        }
        let t0 = Date.now
        if busy?.frame != frame.id, let grid = frame.busyGrid() { busy = (frame.id, grid) }
        guard var grid = busy?.grid else { return nil }
        if let seen, seen.display == frame.display, frame.at.timeIntervalSince(seen.at) < 10 {
            grid = grid.addingText(ScreenVision.lineRects(seen))
        }
        log.debug("busy grid \(grid.columns)x\(grid.rows) in \(Int(Date.now.timeIntervalSince(t0) * 1000)) ms")
        return ScreenRoom(displayID: frame.display.id, frameID: frame.id, grid: grid, avoid: excluded + chrome, pointer: pointer)
    }

    func jpeg() async -> Data? {
        guard let frame = try? await current() else { return nil }
        return SightGrounder.jpeg(frame.pixels)
    }

    /// The selection and the front document from Accessibility, and the screen's text when a recent frame was read;
    /// it never waits for OCR.
    func sketchContext() async -> String {
        var (r, url) = await MainActor.run { FrontApp.read() }
        if let url { r.document = documentText(url) }
        if let seen, Date.now.timeIntervalSince(seen.at) < 10 { r.screenText = seen.lines.map(\.string).joined(separator: "\n") }
        return r.sketchContext
    }

    /// The stream's latest frame; before its first one, a single screenshot.
    func current() async throws -> ScreenFrame {
        if let frame = stream.latest { return frame }
        let display = try await ScreenStream.pointerDisplay()
        let (filter, config) = try await ScreenStream.capture(display)
        let buffer = try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: config)
        guard let pixels = buffer.imageBuffer else { throw CocoaError(.featureUnsupported) }
        return ScreenFrame(pixels: pixels, display: display)
    }

    /// Vision's text of a frame, once per frame.
    func ocr(_ frame: ScreenFrame) throws -> Seen {
        if let seen, seen.frame.id == frame.id { return seen }
        let t0 = Date.now
        let fresh = try ScreenVision.read(frame)
        log.debug("OCR: \(fresh.lines.count) lines in \(Int(Date.now.timeIntervalSince(t0) * 1000)) ms")
        seen = fresh
        return fresh
    }

    func documentText(_ url: URL) -> ScreenReading.Document? {
        let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let d = document, d.url == url, d.date == date { return d.reading }
        guard let source = Extractor.source(of: url) else { return nil }
        let reading = ScreenReading.Document(name: source.name, kind: source.kind.rawValue, text: source.text)
        document = (url, date, reading)
        return reading
    }
}

extension ScreenFrame {
    /// How busy each 24 pt tile of this frame is, from a grayscale copy at an eighth of its size.
    func busyGrid() -> BusyGrid? {
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &image)
        guard let image else { return nil }
        let (w, h) = (max(1, image.width / 8), max(1, image.height / 8))
        var gray = [UInt8](repeating: 0, count: w * h)
        let drawn = gray.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        return BusyGrid.measuring(luma: gray.map { Float($0) / 255 }, width: w, height: h, bounds: display.frame)
    }
}

extension NSScreen {
    /// The menu bar and the Dock: the parts of the screen outside its visible frame.
    var chrome: [CGRect] {
        let (f, v) = (frame, visibleFrame)
        return [CGRect(x: f.minX, y: v.maxY, width: f.width, height: f.maxY - v.maxY),
                CGRect(x: f.minX, y: f.minY, width: f.width, height: v.minY - f.minY),
                CGRect(x: f.minX, y: f.minY, width: v.minX - f.minX, height: f.height),
                CGRect(x: v.maxX, y: f.minY, width: f.maxX - v.maxX, height: f.height)].filter { $0.width > 0 && $0.height > 0 }
    }
}
