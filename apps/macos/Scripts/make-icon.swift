// Renders a 1024pt app icon master from the shared square artwork.
//
// The source PNG already carries its own rounded-square shape with transparent
// corners. macOS 26 draws legacy `.icns` artwork on a system squircle plate, so
// adding another ring of padding here would make the icon look like a small
// square inside a plate; the master therefore keeps the artwork at full bleed
// and only normalises size, colour space and alpha.
//
// usage: swift Scripts/make-icon.swift <source.png> <out-1024.png>

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    FileHandle.standardError.write("usage: make-icon.swift <source.png> <out-1024.png>\n".data(using: .utf8)!)
    exit(2)
}

let sourceURL = URL(fileURLWithPath: arguments[1])
let outputURL = URL(fileURLWithPath: arguments[2])
let canvas = 1024

guard
    let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
else {
    FileHandle.standardError.write("cannot read source image: \(sourceURL.path)\n".data(using: .utf8)!)
    exit(1)
}

let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
guard let context = CGContext(
    data: nil,
    width: canvas,
    height: canvas,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    FileHandle.standardError.write("cannot create bitmap context\n".data(using: .utf8)!)
    exit(1)
}

context.interpolationQuality = .high
context.draw(image, in: CGRect(x: 0, y: 0, width: canvas, height: canvas))

guard
    let rendered = context.makeImage(),
    let destination = CGImageDestinationCreateWithURL(
        outputURL as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    )
else {
    FileHandle.standardError.write("cannot encode icon\n".data(using: .utf8)!)
    exit(1)
}

CGImageDestinationAddImage(destination, rendered, nil)
guard CGImageDestinationFinalize(destination) else {
    FileHandle.standardError.write("cannot write \(outputURL.path)\n".data(using: .utf8)!)
    exit(1)
}
print("wrote \(outputURL.path)")
