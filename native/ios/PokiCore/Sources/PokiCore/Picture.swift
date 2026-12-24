import Foundation
#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

/// A coarse look at a screenshot: the picture as a small grid of grey levels, so two reads can be
/// told apart by what a person would call a change, not by a pixel. A scroll indicator fading out,
/// a cursor blinking or the clock ticking moves a few cells a little; a sheet, a photo or a page
/// coming in moves many cells a lot.
struct PictureSketch: Equatable {
    static let columns = 32, rows = 64
    var cells: [UInt8]
    /// The exact bytes, where the picture cannot be decoded (Linux): then only sameness is known.
    var hash: UInt64?

    /// How the picture differs from another: the share of cells that moved by more than 12 of 255,
    /// and the box holding all of them, in parts of the width and height (0 to 1). nil where only
    /// sameness is known (hashed).
    struct Change: Equatable { var share: Double; var x: Double, y: Double, width: Double, height: Double }
    func change(from other: PictureSketch) -> Change? {
        guard hash == nil, other.hash == nil, cells.count == other.cells.count, !cells.isEmpty else { return nil }
        var moved = 0, left = Self.columns, right = -1, top = Self.rows, bottom = -1
        for (i, (a, b)) in zip(cells, other.cells).enumerated() where abs(Int(a) - Int(b)) > 12 {
            moved += 1
            let column = i % Self.columns, row = i / Self.columns
            left = min(left, column); right = max(right, column); top = min(top, row); bottom = max(bottom, row)
        }
        guard moved > 0 else { return Change(share: 0, x: 0, y: 0, width: 0, height: 0) }
        return Change(share: Double(moved) / Double(cells.count), x: Double(left) / Double(Self.columns), y: Double(top) / Double(Self.rows),
                      width: Double(right - left + 1) / Double(Self.columns), height: Double(bottom - top + 1) / Double(Self.rows))
    }

    /// Whether a person would see a change: over 1 % of the cells differ by more than 12 of 255.
    func differs(from other: PictureSketch) -> Bool {
        if let hash, let o = other.hash { return hash != o }
        guard let change = change(from: other) else { return true }
        return change.share > 0.01
    }

    func differs(from other: PictureSketch, inside frame: Rect, on screen: ScreenSize) -> Bool? {
        guard cells.count == Self.columns * Self.rows, other.cells.count == cells.count else { return nil }
        var sawCell = false
        for (index, (a, b)) in zip(cells, other.cells).enumerated() {
            let x = (Double(index % Self.columns) + 0.5) * screen.width / Double(Self.columns)
            let y = (Double(index / Self.columns) + 0.5) * screen.height / Double(Self.rows)
            guard frame.contains((x, y)) else { continue }
            sawCell = true
            if abs(Int(a) - Int(b)) > 12 { return true }
        }
        return sawCell ? false : nil
    }

    #if canImport(CoreGraphics) && canImport(ImageIO)
    init?(cgImage: CGImage) {
        guard let context = CGContext(data: nil, width: Self.columns, height: Self.rows, bitsPerComponent: 8, bytesPerRow: Self.columns, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            return nil
        }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: Self.columns, height: Self.rows))
        guard let data = context.data else { return nil }
        cells = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: Self.columns * Self.rows))
        hash = nil
    }
    #endif

    init(png: Data) {
        #if canImport(CoreGraphics) && canImport(ImageIO)
        if png.count >= 16,
           let source = CGImageSourceCreateWithData(png as CFData, nil),
           CGImageSourceGetCount(source) > 0 {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 128,
            ]
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
            if let image, let sketched = PictureSketch(cgImage: image) {
                self = sketched
                return
            }
        }
        #endif
        cells = []
        hash = fingerprint(png)
    }
}
