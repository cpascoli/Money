// Draws the app icon: swift tools/make_icon.swift <output.png>
import AppKit

let size = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func rgb(_ hex: UInt32) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: 1)
}

// Background: deep green to teal, bottom-left to top-right.
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [rgb(0x06302b), rgb(0x0f6b5c)] as CFArray,
                          locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size, y: size), options: [])

// Four rising bars; the last one is the highlight.
let heights: [CGFloat] = [250, 380, 330, 560]
let width: CGFloat = 132, gap: CGFloat = 52, base: CGFloat = 230
let left = (CGFloat(size) - (width * 4 + gap * 3)) / 2
for (i, h) in heights.enumerated() {
    let rect = CGRect(x: left + CGFloat(i) * (width + gap), y: base, width: width, height: h)
    ctx.setFillColor(i == 3 ? rgb(0xffb547) : rgb(0xe9f5f1))
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 34, cornerHeight: 34, transform: nil))
    ctx.fillPath()
}
// A thin baseline under the bars.
ctx.setFillColor(rgb(0xe9f5f1).copy(alpha: 0.35)!)
ctx.addPath(CGPath(roundedRect: CGRect(x: left - 30, y: base - 46, width: width * 4 + gap * 3 + 60, height: 14),
                   cornerWidth: 7, cornerHeight: 7, transform: nil))
ctx.fillPath()

try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
