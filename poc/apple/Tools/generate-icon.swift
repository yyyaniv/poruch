// Run from the repository root: swift poc/apple/Tools/generate-icon.swift
import AppKit

let root = URL(fileURLWithPath: "poc/apple/Resources/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
let variants: [(idiom: String, size: Int, scale: Int)] =
    [("universal", 1024, 1)] + [16, 32, 128, 256, 512].flatMap { size in
        [("mac", size, 1), ("mac", size, 2)]
    }
let terra = CGColor(red: 185/255, green: 93/255, blue: 67/255, alpha: 1)
let cream = CGColor(red: 1, green: 252/255, blue: 247/255, alpha: 1)
var entries: [[String: String]] = []
for variant in variants {
    let pixels = variant.size * variant.scale
    let bitmap = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    bitmap.scaleBy(x: CGFloat(pixels)/1024, y: CGFloat(pixels)/1024)
    bitmap.setFillColor(terra)
    bitmap.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    bitmap.setStrokeColor(cream)
    bitmap.setLineWidth(42)
    bitmap.setLineCap(.round)
    bitmap.move(to: CGPoint(x: 331, y: 394))
    bitmap.addCurve(to: CGPoint(x: 693, y: 630), control1: CGPoint(x: 480, y: 371), control2: CGPoint(x: 546, y: 663))
    bitmap.strokePath()
    bitmap.setFillColor(cream)
    for point in [CGPoint(x: 331, y: 394), CGPoint(x: 693, y: 630)] {
        bitmap.fillEllipse(in: CGRect(x: point.x-66, y: point.y-66, width: 132, height: 132))
    }
    let filename = "\(variant.idiom)-\(variant.size)@\(variant.scale)x.png"
    let representation = NSBitmapImageRep(cgImage: bitmap.makeImage()!)
    try representation.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent(filename))
    var entry = ["idiom": variant.idiom, "size": "\(variant.size)x\(variant.size)", "filename": filename]
    if variant.idiom == "mac" { entry["scale"] = "\(variant.scale)x" }
    else { entry["platform"] = "ios" }
    entries.append(entry)
}
let contents: [String: Any] = ["images": entries, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: root.appendingPathComponent("Contents.json"))
