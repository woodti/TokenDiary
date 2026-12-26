#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

/// 程序化生成 Token 用量图标：用量环 + 三根柱子。
let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let resourcesDir = root.appendingPathComponent("Resources", isDirectory: true)
let iconsetDir = FileManager.default.temporaryDirectory.appendingPathComponent("TokenUsage-\(UUID().uuidString).iconset", isDirectory: true)
let outputICNS = resourcesDir.appendingPathComponent("AppIcon.icns")
try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconsetDir) }

func renderIcon(pixels: Int) -> CGImage {
    let size = CGFloat(pixels)
    let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, 1])! }
    let inset = size * 0.088
    let card = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let w = card.width
    let cardPath = CGPath(roundedRect: card, cornerWidth: w * 0.2237, cornerHeight: w * 0.2237, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.015), blur: size * 0.03, color: CGColor(gray: 0, alpha: 0.24))
    ctx.setFillColor(color(0.98, 0.98, 0.99))
    ctx.addPath(cardPath); ctx.fillPath(); ctx.restoreGState()

    // 用量环：灰底上走了约七成，中间三根柱子
    let center = CGPoint(x: card.midX, y: card.midY), radius = w * 0.315
    func arc(_ from: CGFloat, _ to: CGFloat, _ c: CGColor) {
        ctx.setStrokeColor(c); ctx.setLineWidth(w * 0.105); ctx.setLineCap(.round)
        ctx.addArc(center: center, radius: radius, startAngle: from * .pi / 180, endAngle: to * .pi / 180, clockwise: true)
        ctx.strokePath()
    }
    arc(90, -270, color(0.90, 0.91, 0.93))
    arc(90, -165, color(0.0, 0.53, 1.0))
    let barWidth = w * 0.082, gap = w * 0.042, base = center.y - w * 0.125
    for (index, height) in [0.13, 0.25, 0.19].enumerated() {
        let x = center.x - barWidth * 1.5 - gap + CGFloat(index) * (barWidth + gap)
        let bar = CGRect(x: x, y: base, width: barWidth, height: w * height)
        ctx.setFillColor(index == 1 ? color(1.0, 0.55, 0.16) : color(0.0, 0.53, 1.0))
        ctx.addPath(CGPath(roundedRect: bar, cornerWidth: barWidth * 0.36, cornerHeight: barWidth * 0.36, transform: nil)); ctx.fillPath()
    }
    return ctx.makeImage()!
}

for (name, px) in [("icon_16x16.png", 16), ("icon_16x16@2x.png", 32), ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
                   ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256), ("icon_256x256.png", 256),
                   ("icon_256x256@2x.png", 512), ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)] {
    try NSBitmapImageRep(cgImage: renderIcon(pixels: px)).representation(using: .png, properties: [:])!
        .write(to: iconsetDir.appendingPathComponent(name), options: .atomic)
}
let docsIcon = root.appendingPathComponent("docs/icon.png")
try NSBitmapImageRep(cgImage: renderIcon(pixels: 512)).representation(using: .png, properties: [:])!.write(to: docsIcon, options: .atomic)
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]
try p.run(); p.waitUntilExit()
guard p.terminationStatus == 0 else { exit(p.terminationStatus) }
print("Generated \(outputICNS.path)")
