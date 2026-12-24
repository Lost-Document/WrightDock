import CoreGraphics

/// Vertical Dock's mark: three names, and beside the middle one the tall bar
/// the dock gives the app in front. The app icon and the menu bar icon are
/// both drawn from this.
///
/// In a unit square, measured from the top left.
public enum BrandMark {
    public static let bar = CGRect(x: 0, y: 0.28, width: 0.15, height: 0.44)
    /// Top to bottom; the middle one is the app in front.
    public static let rows = [
        CGRect(x: 0.31, y: 0.05, width: 0.52, height: 0.16),
        CGRect(x: 0.31, y: 0.42, width: 0.69, height: 0.16),
        CGRect(x: 0.31, y: 0.79, width: 0.40, height: 0.16),
    ]
    public static let front = 1

    /// A part of the mark, in a square of y-up drawing coordinates.
    public static func place(_ part: CGRect, in square: CGRect) -> CGRect {
        CGRect(x: square.minX + part.minX * square.width, y: square.maxY - part.maxY * square.height,
               width: part.width * square.width, height: part.height * square.height)
    }
}
