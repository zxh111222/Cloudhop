import Foundation
import SkyPixels

/// A frame is compared with the most recent reported change, so many small
/// edits can still accumulate. Coordinates are in screenshot pixels.
public struct FrameGate {
    public static let cols = Int(SKY_COLUMNS), rows = Int(SKY_ROWS)
    public var threshold: Int
    public private(set) var last: [UInt8]?
    /// A local-only footprint for the last reported delta, never an image.
    public private(set) var changedTiles: [UInt32]?
    private var previousSize: (Int, Int)?
    public init(threshold: Int = 6) { self.threshold = threshold }

    /// The caller must hold a read lock on at least height * bytesPerRow bytes.
    public static func grid(bytes: UnsafeRawPointer, width: Int, height: Int, bytesPerRow: Int) -> [UInt8] {
        guard width > 0, height > 0, bytesPerRow > 0 else { return [] }
        return [UInt8](unsafeUninitializedCapacity: cols * rows) { buffer, written in
            let ok = sky_luma(bytes.assumingMemoryBound(to: UInt8.self), width, height, bytesPerRow, buffer.baseAddress)
            written = ok ? cols * rows : 0
        }
    }

    /// Invalid or incomplete buffers never poison the baseline. A change of
    /// geometry invalidates it even for a uniformly coloured window.
    public mutating func feed(_ grid: [UInt8], width: Int, height: Int) -> [Int]? {
        changedTiles = nil
        guard grid.count == Self.cols * Self.rows, width > 0, height > 0,
              width <= Int(UInt32.max), height <= Int(UInt32.max) else { return nil }
        guard let prev = last, let size = previousSize, size == (width, height) else {
            last = grid
            previousSize = (width, height)
            return [0, 0, width, height]
        }
        var bounds = SkyBounds()
        let limit = UInt8(clamping: threshold)
        var tiles = [UInt32](repeating: 0, count: Int(SKY_TILE_ROWS))
        let changed = prev.withUnsafeBufferPointer { a in
            grid.withUnsafeBufferPointer { b in
                sky_change_tiles(a.baseAddress, b.baseAddress, limit, &bounds, &tiles)
            }
        }
        guard changed else { return nil }
        changedTiles = tiles
        last = grid
        let x = Int(bounds.left) * width / Self.cols, y = Int(bounds.top) * height / Self.rows
        let x1 = (Int(bounds.right) * width + Self.cols - 1) / Self.cols
        let y1 = (Int(bounds.bottom) * height + Self.rows - 1) / Self.rows
        return [x, y, x1 - x, y1 - y]
    }

    public mutating func reset() { last = nil; previousSize = nil; changedTiles = nil }
}
