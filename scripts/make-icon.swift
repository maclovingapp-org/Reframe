#!/usr/bin/env swift
// Renders Reframe's app icon (macOS icon grid: 824 pt artwork on a 1024 pt canvas)
// into AppIcon.appiconset. Concept: a composition being reframed — a large frame with a
// smaller, offset crop inside it, its corners marked like crop handles.
import AppKit
import CoreGraphics

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func render(size: Int) -> Data {
    let s = CGFloat(size)
    let space = CGColorSpace(name: CGColorSpace.displayP3)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s / 1024, y: s / 1024)

    // Squircle body with a soft shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(CGColor(gray: 0.1, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    // Deep twilight gradient.
    let bg = CGGradient(colorsSpace: space, colors: [
        CGColor(colorSpace: space, components: [0.13, 0.16, 0.42, 1])!,
        CGColor(colorSpace: space, components: [0.29, 0.20, 0.62, 1])!,
        CGColor(colorSpace: space, components: [0.93, 0.38, 0.52, 1])!,
    ] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 160, y: 960), end: CGPoint(x: 880, y: 80), options: [])
    // Gentle top sheen.
    let sheen = CGGradient(colorsSpace: space, colors: [CGColor(gray: 1, alpha: 0.18), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])

    // Outer frame: the original composition.
    let outer = CGRect(x: 214, y: 290, width: 596, height: 444)
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.38))
    ctx.setLineWidth(14)
    ctx.addPath(CGPath(roundedRect: outer, cornerWidth: 30, cornerHeight: 30, transform: nil))
    ctx.strokePath()

    // Inner crop: brighter fill, offset to suggest reframing.
    let inner = CGRect(x: 380, y: 330, width: 300, height: 300)
    ctx.setFillColor(CGColor(gray: 1, alpha: 0.16))
    ctx.fill(inner)
    // Thirds.
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.35))
    ctx.setLineWidth(4)
    for f in [1.0 / 3, 2.0 / 3] {
        ctx.move(to: CGPoint(x: inner.minX + inner.width * f, y: inner.minY))
        ctx.addLine(to: CGPoint(x: inner.minX + inner.width * f, y: inner.maxY))
        ctx.move(to: CGPoint(x: inner.minX, y: inner.minY + inner.height * f))
        ctx.addLine(to: CGPoint(x: inner.maxX, y: inner.minY + inner.height * f))
    }
    ctx.strokePath()
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95))
    ctx.setLineWidth(6)
    ctx.stroke(inner)

    // Corner brackets — the crop handles.
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 8, color: CGColor(gray: 0, alpha: 0.3))
    let len: CGFloat = 92, w: CGFloat = 26
    for (x, y, sx, sy) in [(inner.minX, inner.minY, 1.0, 1.0), (inner.maxX, inner.minY, -1.0, 1.0),
                           (inner.minX, inner.maxY, 1.0, -1.0), (inner.maxX, inner.maxY, -1.0, -1.0)] {
        let ox = sx > 0 ? x - w / 2 : x - len + w / 2
        let oy = sy > 0 ? y - w / 2 : y - w / 2
        ctx.addPath(CGPath(roundedRect: CGRect(x: ox, y: oy, width: len, height: w), cornerWidth: 6, cornerHeight: 6, transform: nil))
        let vy = sy > 0 ? y - w / 2 : y - len + w / 2
        ctx.addPath(CGPath(roundedRect: CGRect(x: x - w / 2, y: vy, width: w, height: len), cornerWidth: 6, cornerHeight: 6, transform: nil))
    }
    ctx.fillPath()
    ctx.restoreGState()

    let image = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: image)
    return rep.representation(using: .png, properties: [:])!
}

var entries: [String] = []
for (points, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for scale in scales {
        let px = points * scale
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! render(size: px).write(to: output.appendingPathComponent(name))
        entries.append("""
            { "filename" : "\(name)", "idiom" : "mac", "scale" : "\(scale)x", "size" : "\(points)x\(points)" }
        """)
    }
}
let contents = "{\n  \"images\" : [\n\(entries.joined(separator: ",\n"))\n  ],\n  \"info\" : { \"author\" : \"xcode\", \"version\" : 1 }\n}\n"
try! contents.write(to: output.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("Wrote icon set to \(output.path)")
