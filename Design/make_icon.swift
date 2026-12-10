// Renders Murmur's app icon: two staggered KTV lyric lines on cobalt, the second mid-fill.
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

let h: CGFloat = 132, gap: CGFloat = 84
let top = (CGFloat(size) + h * 2 + gap) / 2   // y of line 1's top (CG origin is bottom-left)
func bar(_ x0: CGFloat, _ x1: CGFloat, _ y: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x0, y: y, width: x1 - x0, height: h), cornerWidth: h / 2, cornerHeight: h / 2, transform: nil)
}
// Line 1: sung, fully inked, left-aligned.
ctx.setFillColor(color(0xFFFFFF))
ctx.addPath(bar(172, 724, top - h)); ctx.fillPath()
// Line 2: right-aligned, filled up to the wipe point, the rest still a guess.
let l2 = bar(300, 852, top - h * 2 - gap)
ctx.setFillColor(color(0xFFFFFF, 0.34))
ctx.addPath(l2); ctx.fillPath()
ctx.saveGState()
ctx.addPath(l2); ctx.clip()
ctx.setFillColor(color(0xFFFFFF))
ctx.fill(CGRect(x: 300, y: 0, width: 300, height: CGFloat(size)))
ctx.restoreGState()

let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
CGImageDestinationFinalize(dest)
print("wrote \(out)")
