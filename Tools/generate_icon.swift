//
//  generate_icon.swift
//  OSSTempo — headless app-icon generator (Core Graphics + ImageIO).
//
//  Renders three 1024×1024 PNGs (Any/dark, Dark, Tinted/grayscale) into the
//  AppIcon.appiconset, matching the web-client palette. No text (the wordmark
//  lives on the title screen).
//
//  Run:  swift Tools/generate_icon.swift
//

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let outDir = "OSSTempo/Assets.xcassets/AppIcon.appiconset"

struct Palette {
    let green: CGColor
    let amber: CGColor
    let red: CGColor
    let comet: CGColor
    let grayscale: Bool
}

func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

let colorPalette = Palette(
    green: rgb(0x45, 0xDD, 0x8B), amber: rgb(0xFF, 0xB2, 0x4D),
    red: rgb(0xFF, 0x5D, 0x4A), comet: rgb(255, 255, 255), grayscale: false)
// Tinted: pure luminance — the system applies the user's tint.
let tintedPalette = Palette(
    green: rgb(150, 150, 150), amber: rgb(200, 200, 200),
    red: rgb(110, 110, 110), comet: rgb(255, 255, 255), grayscale: true)

func makeContext() -> CGContext {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    return CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                     bytesPerRow: 0, space: cs,
                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func dot(_ ctx: CGContext, _ x: Double, _ y: Double, _ r: Double, _ color: CGColor) {
    ctx.setFillColor(color)
    ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
}

func render(_ palette: Palette) -> CGImage {
    let ctx = makeContext()
    let S = Double(size)

    // Background: vertical graphite gradient #0a0d0b → #15191F.
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let grad = CGGradient(colorsSpace: cs,
                          colors: [rgb(0x15, 0x19, 0x1F), rgb(0x0A, 0x0D, 0x0B)] as CFArray,
                          locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: S), end: CGPoint(x: 0, y: 0), options: [])

    // Subtle grain.
    var seed: UInt64 = 0x9E3779B97F4A7C15
    func rand() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double((seed >> 33) & 0xFFFF) / 65535.0 }
    ctx.setFillColor(CGColor(gray: 1, alpha: 0.018))
    for _ in 0..<9000 {
        let x = rand() * S, y = rand() * S
        ctx.fill(CGRect(x: x, y: y, width: 2, height: 2))
    }

    let midY = S * 0.5
    // Thin low-opacity pendulum arc above the centerline.
    ctx.setStrokeColor(CGColor(gray: 1, alpha: palette.grayscale ? 0.10 : 0.08))
    ctx.setLineWidth(6)
    ctx.addArc(center: CGPoint(x: S * 0.5, y: midY - S * 0.40), radius: S * 0.34,
               startAngle: .pi * 0.78, endAngle: .pi * 0.22, clockwise: true)
    ctx.strokePath()

    // Dim dot centerline.
    let count = 23
    let left = S * 0.12, right = S * 0.88
    for i in 0..<count {
        let x = left + (right - left) * Double(i) / Double(count - 1)
        dot(ctx, x, midY, 6, CGColor(gray: 1, alpha: 0.12))
    }

    func atFrac(_ f: Double) -> Double { left + (right - left) * f }

    // Reference dots: green center, amber right-of-center (reach), dim red far right.
    dot(ctx, atFrac(0.5), midY, 26, palette.green)
    dot(ctx, atFrac(0.74), midY, 26, palette.amber)
    dot(ctx, atFrac(1.0), midY, 18, palette.red.copy(alpha: 0.75)!)

    // White comet with a short rightward fading tail (between center and amber).
    for k in 0..<7 {
        let f = 0.64 - Double(k) * 0.022
        let alpha = 1.0 - Double(k) * 0.13
        dot(ctx, atFrac(f), midY, 22 - Double(k) * 2.2, palette.comet.copy(alpha: alpha)!)
    }

    return ctx.makeImage()!
}

func write(_ image: CGImage, _ name: String) {
    let url = URL(fileURLWithPath: "\(outDir)/\(name)")
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        FileHandle.standardError.write("failed to create destination for \(name)\n".data(using: .utf8)!)
        exit(1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
    print("wrote \(name)")
}

write(render(colorPalette), "icon-any.png")
write(render(colorPalette), "icon-dark.png")
write(render(tintedPalette), "icon-tinted.png")
print("done")
