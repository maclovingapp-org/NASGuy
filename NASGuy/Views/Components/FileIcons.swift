import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The icons Finder uses: the system's folder, and the icon of the app or type
/// that owns a file's extension on this Mac.
@MainActor
enum SystemFileIcon {
    private static var cache: [String: NSImage] = [:]

    static func image(for item: RemoteFile) -> NSImage {
        if item.isDirectory { return folder }
        let key = item.fileExtension
        if let cached = cache[key] { return cached }
        let icon = NSWorkspace.shared.icon(for: item.contentType ?? .data)
        if cache.count < 512 { cache[key] = icon }
        return icon
    }

    /// A large icon as an image file, for Quick Look.
    static func png(for item: RemoteFile) -> Data? {
        let size = NSSize(width: 256, height: 256)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 512, pixelsHigh: 512, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image(for: item).draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    static let folder = NSWorkspace.shared.icon(for: .folder)
}

/// The icon for a remote file or folder at `size` points.
struct RemoteFileGlyph: View {
    var item: RemoteFile
    var size: CGFloat

    var body: some View { GlyphImage(image: SystemFileIcon.image(for: item), size: size) }
}

/// A folder or shared folder.
struct FolderGlyph: View {
    var size: CGFloat

    var body: some View { GlyphImage(image: SystemFileIcon.folder, size: size) }
}

private struct GlyphImage: View {
    var image: NSImage
    var size: CGFloat

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
