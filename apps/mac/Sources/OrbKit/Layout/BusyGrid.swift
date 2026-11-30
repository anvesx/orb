import CoreGraphics

/// How busy each tile of a screen is, 0 calm to 1 busy (drawing-engine.md section 7.1), in points with y up: tile
/// (0, 0) is the bottom-left. The app builds one per frame; everything that reads it is pure.
public struct BusyGrid: Equatable, Sendable {
    public static let tile: CGFloat = 24
    /// The mean gradient (luma 0…1 per pixel) that counts as fully busy.
    static let fullScale: Float = 0.12

    public var origin: CGPoint
    public var tile: CGFloat
    public var columns: Int
    public var rows: Int
    /// Row-major from the bottom row.
    public var busyness: [CGFloat]

    public init(origin: CGPoint = .zero, tile: CGFloat = BusyGrid.tile, columns: Int, rows: Int, busyness: [CGFloat]) {
        precondition(busyness.count == columns * rows, "one value per tile")
        (self.origin, self.tile, self.columns, self.rows, self.busyness) = (origin, tile, columns, rows, busyness)
    }

    public var bounds: CGRect {
        CGRect(x: origin.x, y: origin.y, width: CGFloat(columns) * tile, height: CGFloat(rows) * tile)
    }

    public subscript(column: Int, row: Int) -> CGFloat { busyness[row * columns + column] }

    /// The tiles `rect` touches, clamped to the grid.
    func tiles(touching rect: CGRect) -> (columns: Range<Int>, rows: Range<Int>) {
        func span(_ low: CGFloat, _ high: CGFloat, _ start: CGFloat, _ count: Int) -> Range<Int> {
            let a = max(0, Int(((low - start) / tile).rounded(.down)))
            let b = min(count, Int(((high - start) / tile).rounded(.up)))
            return a..<max(a, b)
        }
        return (span(rect.minX, rect.maxX, origin.x, columns), span(rect.minY, rect.maxY, origin.y, rows))
    }

    /// The mean busyness of the tiles `rect` touches.
    public func busyness(of rect: CGRect) -> CGFloat {
        let (cs, rs) = tiles(touching: rect)
        guard !cs.isEmpty, !rs.isEmpty else { return 0 }
        return rs.reduce(0) { sum, r in cs.reduce(sum) { $0 + self[$1, r] } } / CGFloat(cs.count * rs.count)
    }

    /// Text is busy even when it is faint: each OCR line adds 0.5 to the tiles it touches.
    public func addingText(_ lines: [CGRect]) -> BusyGrid {
        var out = self
        for line in lines {
            let (cs, rs) = tiles(touching: line)
            for r in rs { for c in cs { out.busyness[r * columns + c] = min(1, out.busyness[r * columns + c] + 0.5) } }
        }
        return out
    }

    /// Busyness from a grayscale frame (luma 0…1, row 0 at the top, as a bitmap is) covering `bounds`: the mean
    /// gradient magnitude per tile, `fullScale` and over counting as 1.
    public static func measuring(luma: [Float], width: Int, height: Int, bounds: CGRect, tile: CGFloat = tile)
        -> BusyGrid {
        precondition(luma.count == width * height, "one luma per pixel")
        let columns = max(1, Int((bounds.width / tile).rounded(.down)))
        let rows = max(1, Int((bounds.height / tile).rounded(.down)))
        var sums = [Float](repeating: 0, count: columns * rows)
        var counts = [Float](repeating: 0, count: columns * rows)
        let (perX, perY) = (CGFloat(width) / bounds.width, CGFloat(height) / bounds.height)
        for y in 0..<height {
            let row = Int(CGFloat(height - 1 - y) / perY / tile)
            guard row < rows else { continue }
            for x in 0..<width {
                let column = Int(CGFloat(x) / perX / tile)
                guard column < columns else { continue }
                let here = luma[y * width + x]
                let dx = x + 1 < width ? abs(luma[y * width + x + 1] - here) : 0
                let dy = y + 1 < height ? abs(luma[(y + 1) * width + x] - here) : 0
                sums[row * columns + column] += dx + dy
                counts[row * columns + column] += 1
            }
        }
        let busy = zip(sums, counts).map { sum, count in CGFloat(min(1, count > 0 ? sum / count / fullScale : 0)) }
        return BusyGrid(origin: bounds.origin, tile: tile, columns: columns, rows: rows, busyness: busy)
    }
}
