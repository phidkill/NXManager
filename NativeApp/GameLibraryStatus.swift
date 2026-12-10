import AppKit
import Foundation
import ImageIO

enum ArtworkSizing {
    private static let imageCache = NSCache<NSString, NSImage>()

    static func loadImage(at path: String, maxPixelSize: Int, cropTransparentMargins: Bool, cropApplicationIcon: Bool, cacheKey: String) -> NSImage? {
        let cacheKey = cacheKey as NSString
        if let cached = imageCache.object(forKey: cacheKey) { return cached }
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let rendered = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let result = cropTransparentMargins || cropApplicationIcon
            ? trimTransparentMargins(in: rendered, cropApplicationIcon: cropApplicationIcon) : rendered
        imageCache.setObject(result, forKey: cacheKey)
        return result
    }

    static func aspectFit(source: CGSize, inside container: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / source.width, container.height / source.height)
        return CGSize(width: source.width * scale, height: source.height * scale)
    }

    static func image(at path: String, cropTransparentMargins: Bool = false) -> NSImage? {
        let cacheKey = "\(path)|crop:\(cropTransparentMargins)" as NSString
        if let cached = imageCache.object(forKey: cacheKey) { return cached }
        guard let source = NSImage(contentsOfFile: path) else { return nil }
        let image = cropTransparentMargins ? trimTransparentMargins(in: source) : source
        imageCache.setObject(image, forKey: cacheKey)
        return image
    }

    static func trimTransparentMargins(in image: NSImage, alphaThreshold: CGFloat = 0.03, cropApplicationIcon: Bool = false) -> NSImage {
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let cgImage = bitmap.cgImage else { return image }

        let bytesPerRow = cgImage.width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * cgImage.height)
        let didRender = pixels.withUnsafeMutableBytes { storage -> Bool in
            guard let context = CGContext(data: storage.baseAddress,
                                          width: cgImage.width,
                                          height: cgImage.height,
                                          bitsPerComponent: 8,
                                          bytesPerRow: bytesPerRow,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGBitmapInfo.byteOrder32Big.union(
                                            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)).rawValue) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
            return true
        }
        guard didRender else { return image }

        let threshold = cropApplicationIcon ? 0.97 : alphaThreshold
        func isOpaque(_ x: Int, _ y: Int) -> Bool {
            CGFloat(pixels[y * bytesPerRow + x * 4 + 3]) / 255 > threshold
        }

        var minX = cgImage.width
        var minY = cgImage.height
        var maxX = -1
        var maxY = -1
        for y in 0..<cgImage.height {
            for x in 0..<cgImage.width {
                guard isOpaque(x, y) else { continue }
                minX = min(minX, x)
                minY = min(minY, y)
                maxX = max(maxX, x)
                maxY = max(maxY, y)
            }
        }

        guard maxX >= minX, maxY >= minY else { return image }
        if cropApplicationIcon {
            // A macOS icon can have rounded corners and a translucent shadow inside its bitmap.
            // Find the largest centered square inside the opaque portion of the icon.
            let side = min(maxX - minX + 1, maxY - minY + 1)
            for length in stride(from: side, through: max(1, side / 2), by: -1) {
                let left = (minX + maxX + 1 - length) / 2
                let top = (minY + maxY + 1 - length) / 2
                let right = left + length - 1
                let bottom = top + length - 1
                if isOpaque(left, top) && isOpaque(right, top)
                    && isOpaque(left, bottom) && isOpaque(right, bottom) {
                    minX = left
                    minY = top
                    maxX = right
                    maxY = bottom
                    break
                }
            }
        }

        guard minX > 0 || minY > 0 || maxX < cgImage.width - 1 || maxY < cgImage.height - 1,
              let cropped = cgImage.cropping(to: CGRect(x: minX, y: minY,
                                                       width: maxX - minX + 1,
                                                       height: maxY - minY + 1)) else { return image }
        return NSImage(cgImage: cropped, size: NSSize(width: cropped.width, height: cropped.height))
    }
}

import SwiftUI

struct AsyncArtwork: View {
    let path: String
    let maxPixelSize: Int
    var cropTransparentMargins = false
    var cropApplicationIcon = false
    var contentMode: ContentMode = .fit
    @State private var loaded: (key: String, image: NSImage?)?

    private var cacheKey: String {
        let file = URL(fileURLWithPath: path)
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return "\(path)|\(maxPixelSize)|\(cropTransparentMargins)|\(cropApplicationIcon)|\(modified?.timeIntervalSinceReferenceDate ?? 0)"
    }

    var body: some View {
        Group {
            if let loaded, loaded.key == cacheKey, let image = loaded.image {
                Image(nsImage: image).interpolation(.medium).resizable()
                    .aspectRatio(image.size.width / image.size.height, contentMode: contentMode)
            } else {
                Color.clear
            }
        }
        .task(id: cacheKey) {
            let key = cacheKey
            let path = path
            let maxPixelSize = maxPixelSize
            let crop = cropTransparentMargins
            let cropIcon = cropApplicationIcon
            let image = await Task.detached(priority: .userInitiated) {
                ArtworkSizing.loadImage(at: path, maxPixelSize: maxPixelSize, cropTransparentMargins: crop,
                                        cropApplicationIcon: cropIcon, cacheKey: key)
            }.value
            guard !Task.isCancelled else { return }
            loaded = (key, image)
        }
    }
}

enum GameLibraryStatus: Equatable {
    case building
    case failed
    case readyToPlay
    case readyToBuild
    case notBuilt

    init(lastBuildStatus: String?, hasCompiledApp: Bool, hasBasePackage: Bool) {
        if lastBuildStatus == "building" { self = .building }
        else if lastBuildStatus == "failed" { self = .failed }
        else if hasCompiledApp { self = .readyToPlay }
        else if hasBasePackage { self = .readyToBuild }
        else { self = .notBuilt }
    }

    var title: String {
        switch self {
        case .building: "BUILDING"
        case .failed: "ERROR"
        case .readyToPlay: "READY TO PLAY"
        case .readyToBuild: "READY TO BUILD"
        case .notBuilt: "NOT BUILT"
        }
    }
}
