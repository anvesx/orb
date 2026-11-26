import CoreGraphics
@preconcurrency import CoreVideo
import Foundation

/// Takes the shared display's frames for the call's video track.
public typealias ScreenSink = @Sendable (CVPixelBuffer) -> Void

/// The screen, as the call uses it: the frames, the reading, and where a target is. The ScreenCaptureKit, Vision and
/// Accessibility implementation is in OrbApp; tests use a fake.
public protocol ScreenService: Sendable {
    /// Whether orb may capture the screen. With `ask`, macOS asks the person the first time.
    func allowed(ask: Bool) async -> Bool
    /// Sends a frame of the display under the pointer to `sink` every second; nil stops.
    func feed(_ sink: ScreenSink?) async
    func read() async -> ScreenReading
    /// Reads the latest frame's text ahead of a `read`, which then answers from the cache (voice-latency.md LAT-5).
    func prepare() async
    func ground(_ target: Target) async -> Grounded
    /// The mean luma (0 black, 1 white) of the latest frame in an 8 pt ring around `rects`, for the ink's contrast.
    func luma(around rects: [CGRect]) async -> CGFloat?
    /// The display under the pointer as a card's placement sees it; nil without a frame. Fast: no OCR of its own.
    func room() async -> ScreenRoom?
    /// The latest frame as the JPEG the vision models take (1280 px on the long side, quality 0.7).
    func jpeg() async -> Data?
    /// The text the diagram writer reads beside the picture (`ScreenReading.sketchContext`), without waiting for OCR.
    func sketchContext() async -> String
}

extension ScreenService {
    public func prepare() async {}
    public func luma(around rects: [CGRect]) async -> CGFloat? { nil }
    public func room() async -> ScreenRoom? { nil }
    public func jpeg() async -> Data? { nil }
    public func sketchContext() async -> String { "" }
}

/// The app's side of `read_screen`.
public enum ScreenRPC {
    public static let read = "orb.screen.read"

    public static func answerRead(_ screen: ScreenService) async -> (answer: String, reading: ScreenReading) {
        let reading = await screen.read().budgeted()
        return (reading.encoded() ?? CanvasAnswer.failed("orb could not read the screen.").json, reading)
    }
}
