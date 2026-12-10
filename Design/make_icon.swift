// Renders Murmur's app icon: a white microphone on flat cobalt.
// Run: swift Design/make_icon.swift App/Assets.xcassets/AppIcon.appiconset/icon.png
import CoreGraphics
import Foundation
import ImageIO

let size = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
// Opaque RGB (App Store icons must not carry alpha).
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

// Flat cobalt ground (iOS applies the corner mask).
ctx.setFillColor(color(0x2B4BFF))
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

// Work in top-left coordinates.
ctx.translateBy(x: 0, y: CGFloat(size))
ctx.scaleBy(x: 1, y: -1)

let cx: CGFloat = 512
let stroke: CGFloat = 58
let top: CGFloat = 184           // capsule top; whole glyph spans ~178...852, centered
let capW: CGFloat = 264, capH: CGFloat = 424

ctx.setFillColor(color(0xFFFFFF))
ctx.setStrokeColor(color(0xFFFFFF))
ctx.setLineWidth(stroke)
ctx.setLineCap(.round)

// Capsule.
ctx.addPath(CGPath(roundedRect: CGRect(x: cx - capW / 2, y: top, width: capW, height: capH),
                   cornerWidth: capW / 2, cornerHeight: capW / 2, transform: nil))
ctx.fillPath()

// Holder: a U cradling the lower half of the capsule.
let arcCenterY = top + capH - capW / 2       // level with the capsule's lower round end
let r: CGFloat = capW / 2 + 92
ctx.addArc(center: CGPoint(x: cx, y: arcCenterY), radius: r, startAngle: 0, endAngle: .pi, clockwise: false)
ctx.move(to: CGPoint(x: cx + r, y: arcCenterY))
ctx.addLine(to: CGPoint(x: cx + r, y: arcCenterY - 70))
ctx.move(to: CGPoint(x: cx - r, y: arcCenterY))
ctx.addLine(to: CGPoint(x: cx - r, y: arcCenterY - 70))
ctx.strokePath()

// Stem and base.
let stemTop = arcCenterY + r
let baseY = stemTop + 112
ctx.move(to: CGPoint(x: cx, y: stemTop))
ctx.addLine(to: CGPoint(x: cx, y: baseY))
ctx.move(to: CGPoint(x: cx - 120, y: baseY))
ctx.addLine(to: CGPoint(x: cx + 120, y: baseY))
ctx.strokePath()

let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
CGImageDestinationFinalize(dest)
print("wrote \(out); glyph spans \(top)...\(baseY + stroke / 2)")
