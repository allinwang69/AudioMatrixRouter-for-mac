import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count == 3 else {
    fputs("usage: make-app-icon.swift source.png output.iconset\n", stderr)
    exit(2)
}

let sourceURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputURL = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let fileManager = FileManager.default
try fileManager.createDirectory(at: outputURL, withIntermediateDirectories: true)

guard let sourceImage = NSImage(contentsOf: sourceURL) else {
    fputs("unable to decode app icon source: \(sourceURL.path)\n", stderr)
    exit(1)
}

var proposedRect = NSRect.zero
guard let sourceCGImage = sourceImage.cgImage(
          forProposedRect: &proposedRect,
          context: nil,
          hints: nil
      ) else {
    fputs("unable to decode app icon source: \(sourceURL.path)\n", stderr)
    exit(1)
}

let side = min(sourceCGImage.width, sourceCGImage.height)
let cropRect = CGRect(
    x: (sourceCGImage.width - side) / 2,
    y: (sourceCGImage.height - side) / 2,
    width: side,
    height: side
)
guard let croppedImage = sourceCGImage.cropping(to: cropRect) else {
    fputs("unable to crop app icon source\n", stderr)
    exit(1)
}

let iconSizes: [(name: String, pixels: Int)] = [
    ("icon_16x16", 16),
    ("icon_16x16@2x", 32),
    ("icon_32x32", 32),
    ("icon_32x32@2x", 64),
    ("icon_128x128", 128),
    ("icon_128x128@2x", 256),
    ("icon_256x256", 256),
    ("icon_256x256@2x", 512),
    ("icon_512x512", 512),
    ("icon_512x512@2x", 1024)
]

let colorSpace = CGColorSpaceCreateDeviceRGB()
for icon in iconSizes {
    let pixels = icon.pixels
    guard let context = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: pixels * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("unable to allocate icon bitmap\n", stderr)
        exit(1)
    }
    context.interpolationQuality = .high
    context.draw(
        croppedImage,
        in: CGRect(x: 0, y: 0, width: pixels, height: pixels)
    )
    guard let image = context.makeImage() else {
        fputs("unable to render icon bitmap\n", stderr)
        exit(1)
    }

    let destinationURL = outputURL.appendingPathComponent("\(icon.name).png")
    guard let destination = CGImageDestinationCreateWithURL(
        destinationURL as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        fputs("unable to create icon output: \(destinationURL.path)\n", stderr)
        exit(1)
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        fputs("unable to write icon output: \(destinationURL.path)\n", stderr)
        exit(1)
    }
}
