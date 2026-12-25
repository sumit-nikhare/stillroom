import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageError: Error, Equatable, LocalizedError {
    case unreadable
    public var errorDescription: String? { "This file is not an image the app can read." }
}

/// A photo the user added, reduced to what the model needs. Camera data, location and
/// file paths are dropped as soon as it is loaded.
public struct ImportedImage: Identifiable, Equatable, @unchecked Sendable {
    public let id = UUID()
    public let image: CGImage
    public let png: Data

    /// Larger photos cost memory without improving a result of about one megapixel.
    public static let maxSide = 1536

    public init(data: Data) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw ImageError.unreadable }
        try self.init(source: source)
    }

    public init(contentsOf url: URL) throws {
        // A dragged link must never turn into a download.
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw ImageError.unreadable }
        try self.init(source: source)
    }

    private init(source: CGImageSource) throws {
        guard let image = ImageTools.thumbnail(source, maxSide: Self.maxSide) else { throw ImageError.unreadable }
        self.image = image
        png = try ImageTools.png(image)
    }

    public static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

public enum ImageTools {
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Decodes at the needed size and applies the camera's rotation.
    static func thumbnail(_ source: CGImageSource, maxSide: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ] as CFDictionary)
    }

    public static func load(_ url: URL, maxSide: Int) -> CGImage? {
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return thumbnail(source, maxSide: maxSide)
    }

    public static func decode(_ png: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw ImageError.unreadable }
        return image
    }

    public static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw ImageError.unreadable }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ImageError.unreadable }
        return try PNGMetadata.stripped(data as Data)
    }

    private static func context(_ width: Int, _ height: Int) throws -> CGContext {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ImageError.unreadable }
        context.interpolationQuality = .high
        return context
    }

    /// Scales and centre-crops to exactly `size`, so masks and results line up pixel for pixel.
    public static func filled(_ image: CGImage, size: ImageSize) throws -> CGImage {
        let context = try context(size.width, size.height)
        let scale = max(Double(size.width) / Double(image.width), Double(size.height) / Double(image.height))
        let width = Double(image.width) * scale, height = Double(image.height) * scale
        context.draw(image, in: CGRect(x: (Double(size.width) - width) / 2, y: (Double(size.height) - height) / 2, width: width, height: height))
        guard let result = context.makeImage() else { throw ImageError.unreadable }
        return result
    }

    /// Puts `edited` into `original` where the mask is white. Pixels where the mask is black
    /// are copied from the original, unchanged.
    public static func composite(original: CGImage, edited: CGImage, mask: CGImage) throws -> CGImage {
        let width = original.width, height = original.height
        let base = try context(width, height), top = try context(width, height), cover = try context(width, height)
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        base.draw(original, in: frame)
        top.draw(edited, in: frame)
        cover.draw(mask, in: frame)
        guard let output = base.data?.assumingMemoryBound(to: UInt8.self), let new = top.data?.assumingMemoryBound(to: UInt8.self),
              let weight = cover.data?.assumingMemoryBound(to: UInt8.self) else { throw ImageError.unreadable }
        for pixel in 0..<width * height {
            let amount = Int(weight[pixel * 4])
            guard amount > 0 else { continue }
            for channel in pixel * 4..<pixel * 4 + 4 {
                output[channel] = UInt8((Int(new[channel]) * amount + Int(output[channel]) * (255 - amount) + 127) / 255)
            }
        }
        guard let result = base.makeImage() else { throw ImageError.unreadable }
        return result
    }
}

/// One brush movement. Positions run from 0 to 1 across the image, so a mask fits any size.
public struct MaskStroke: Equatable, Sendable {
    public var points: [CGPoint]
    /// Brush width as a share of the image width.
    public var width: Double
    public var erases: Bool

    public init(points: [CGPoint], width: Double, erases: Bool) {
        self.points = points
        self.width = width
        self.erases = erases
    }
}

public enum MaskRenderer {
    /// White where the image may change, black elsewhere.
    public static func render(_ strokes: [MaskStroke], size: ImageSize) throws -> CGImage {
        guard let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: size.width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw ImageError.unreadable }
        context.setShouldAntialias(false)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for stroke in strokes {
            guard let first = stroke.points.first else { continue }
            context.setStrokeColor(gray: stroke.erases ? 0 : 1, alpha: 1)
            context.setLineWidth(max(1, stroke.width * Double(size.width)))
            // Core Graphics counts from the bottom, the canvas from the top.
            func place(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * Double(size.width), y: (1 - point.y) * Double(size.height)) }
            context.move(to: place(first))
            for point in stroke.points.count > 1 ? stroke.points[1...] : [first] { context.addLine(to: place(point)) }
            context.strokePath()
        }
        guard let image = context.makeImage() else { throw ImageError.unreadable }
        return image
    }

    /// Softens the edge inwards only, so nothing outside the painted area is ever touched.
    public static func softened(_ mask: CGImage, feather: Int) throws -> CGImage {
        guard let context = CGContext(data: nil, width: mask.width, height: mask.height, bitsPerComponent: 8, bytesPerRow: mask.width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw ImageError.unreadable }
        context.draw(mask, in: CGRect(x: 0, y: 0, width: mask.width, height: mask.height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ImageError.unreadable }
        soften(pixels, width: mask.width, height: mask.height, radius: feather)
        guard let image = context.makeImage() else { throw ImageError.unreadable }
        return image
    }

    /// Sets each white pixel by its distance to the nearest black one, up to `radius`.
    private static func soften(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, radius: Int) {
        var distance = (0..<width * height).map { pixels[$0] == 0 ? 0 : radius }
        for y in 0..<height { for x in 0..<width {
            let i = y * width + x
            if x > 0 { distance[i] = min(distance[i], distance[i - 1] + 1) }
            if y > 0 { distance[i] = min(distance[i], distance[i - width] + 1) }
        } }
        for y in (0..<height).reversed() { for x in (0..<width).reversed() {
            let i = y * width + x
            if x < width - 1 { distance[i] = min(distance[i], distance[i + 1] + 1) }
            if y < height - 1 { distance[i] = min(distance[i], distance[i + width] + 1) }
            pixels[i] = UInt8(distance[i] * 255 / radius)
        } }
    }

    public static func png(_ strokes: [MaskStroke], size: ImageSize) throws -> Data { try ImageTools.png(render(strokes, size: size)) }

    /// False when everything painted was erased again.
    public static func hasPaint(_ strokes: [MaskStroke]) -> Bool {
        guard strokes.contains(where: { !$0.erases && !$0.points.isEmpty }),
              let image = try? render(strokes, size: ImageSize(width: 256, height: 256)), let data = image.dataProvider?.data as Data? else { return false }
        return data.contains { $0 > 0 }
    }
}
