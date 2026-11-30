#!/usr/bin/env swift
import Foundation
import CoreGraphics
import ImageIO

// Export the approved transparent foreground into the existing legacy icon
// slots. This is asset preparation only: no crop, redraw, or foreground edits.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let sourceURL = root.appendingPathComponent("design/app-icon/foreground.png")
let catalog = root.appendingPathComponent("ios/LANCam/Assets.xcassets/AppIcon.appiconset")
let background: [CGFloat] = [28.0 / 255.0, 28.0 / 255.0, 30.0 / 255.0, 1]

struct Catalog: Decodable {
    struct Entry: Decodable { let filename: String; let size: String; let scale: String }
    let images: [Entry]
}

func exportIcons() throws {
    guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
          let foreground = CGImageSourceCreateImageAtIndex(source, 0, nil),
          foreground.width == foreground.height,
          let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
        throw NSError(domain: "AppIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "A square foreground PNG is required"])
    }
    let contents = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: catalog.appendingPathComponent("Contents.json")))
    var exports: [String: Int] = [:]
    for entry in contents.images {
        let points = entry.size.split(separator: "x").compactMap { Double($0) }
        guard points.count == 2, points[0] == points[1],
              let scale = Double(entry.scale.dropLast()), entry.scale.hasSuffix("x") else {
            throw NSError(domain: "AppIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid icon slot"])
        }
        let pixels = points[0] * scale
        guard pixels.rounded() == pixels, pixels > 0,
              exports[entry.filename] == nil || exports[entry.filename] == Int(pixels) else {
            throw NSError(domain: "AppIcon", code: 3, userInfo: [NSLocalizedDescriptionKey: "Inconsistent icon dimensions"])
        }
        exports[entry.filename] = Int(pixels)
    }
    for (filename, size) in exports.sorted(by: { $0.key < $1.key }) {
        guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: size * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw NSError(domain: "AppIcon", code: 4, userInfo: [NSLocalizedDescriptionKey: "Cannot create RGB export"])
        }
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size))
        context.setFillColor(CGColor(colorSpace: colorSpace, components: background)!)
        context.fill(bounds)
        context.interpolationQuality = .high
        context.draw(foreground, in: bounds)
        let output = catalog.appendingPathComponent(filename)
        guard let rendered = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(output as CFURL, "public.png" as CFString, 1, nil) else {
            throw NSError(domain: "AppIcon", code: 5, userInfo: [NSLocalizedDescriptionKey: "Cannot create PNG"])
        }
        CGImageDestinationAddImage(destination, rendered, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "AppIcon", code: 6, userInfo: [NSLocalizedDescriptionKey: "PNG export failed"])
        }
        print("Exported \(filename): \(size)x\(size), sRGB, opaque")
    }
}

do { try exportIcons() }
catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
