// Tegner appikonet: oransje lydstolper på gjennomsiktig bakgrunn. Kjør: xcrun swift scripts/icon.swift
// Stolpene er tegnet her fordi Apple ikke tillater SF Symbols i appikoner.
import AppKit

let set = URL(filePath: "App/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
let heights: [CGFloat] = [0.24, 0.56, 1, 0.46, 0.78, 0.36, 0.18]
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let colors = [CGColor(srgbRed: 1, green: 0.69, blue: 0.22, alpha: 1), CGColor(srgbRed: 0.95, green: 0.38, blue: 0.04, alpha: 1)]

func png(_ px: Int) -> Data {
    let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(px), full = s * 0.74, step = s * 0.82 / CGFloat(heights.count), width = step * 0.62
    let path = CGMutablePath()
    for (i, h) in heights.enumerated() {
        let height = max(width, full * h)
        let x = s / 2 + (CGFloat(i) - CGFloat(heights.count - 1) / 2) * step
        path.addRoundedRect(in: CGRect(x: x - width / 2, y: (s - height) / 2, width: width, height: height),
                            cornerWidth: width / 2, cornerHeight: width / 2)
    }
    c.addPath(path); c.clip()
    c.drawLinearGradient(CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!,
                         start: CGPoint(x: 0, y: (s + full) / 2), end: CGPoint(x: 0, y: (s - full) / 2), options: [])
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon-\(size)@\(scale)x.png"
        try png(size * scale).write(to: set.appending(path: name))
        images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
    }
}
let info: [String: Any] = ["author": "xcode", "version": 1]
func write(_ o: [String: Any], _ u: URL) throws { try JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]).write(to: u) }
try write(["images": images, "info": info], set.appending(path: "Contents.json"))
try write(["info": info], set.deletingLastPathComponent().appending(path: "Contents.json"))
