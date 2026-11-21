// Draws the bktranslation icon (blue rounded square, white microphone) as an .iconset folder.
// Usage: swift make-icon.swift <output.iconset>
import AppKit

let dir = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let specs: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in specs {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let k = CGFloat(px) / 1024
    let bg = CGPath(roundedRect: CGRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k),
                    cornerWidth: 185 * k, cornerHeight: 185 * k, transform: nil)
    ctx.addPath(bg)
    ctx.setFillColor(CGColor(red: 0.12, green: 0.435, blue: 0.92, alpha: 1))
    ctx.fillPath()
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.addPath(CGPath(roundedRect: CGRect(x: 432 * k, y: 470 * k, width: 160 * k, height: 300 * k),
                       cornerWidth: 80 * k, cornerHeight: 80 * k, transform: nil))
    ctx.fillPath()
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
    ctx.setLineWidth(max(1.5, 40 * k))
    ctx.setLineCap(.round)
    ctx.addArc(center: CGPoint(x: 512 * k, y: 590 * k), radius: 160 * k, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
    ctx.strokePath()
    ctx.move(to: CGPoint(x: 512 * k, y: 430 * k)); ctx.addLine(to: CGPoint(x: 512 * k, y: 330 * k)); ctx.strokePath()
    ctx.move(to: CGPoint(x: 412 * k, y: 320 * k)); ctx.addLine(to: CGPoint(x: 612 * k, y: 320 * k)); ctx.strokePath()
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
}
