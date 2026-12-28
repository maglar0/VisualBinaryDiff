import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let S = 1024
let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: S * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }

func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(red: r/255.0, green: g/255.0, blue: b/255.0, alpha: a)
}

// Rounded-square background with a subtle vertical gradient.
let bgRect = CGRect(x: 52, y: 52, width: 920, height: 920)
let bgPath = CGPath(roundedRect: bgRect, cornerWidth: 205, cornerHeight: 205, transform: nil)
ctx.saveGState()
ctx.addPath(bgPath)
ctx.clip()
let gradient = CGGradient(colorsSpace: cs, colors: [color(250,250,252), color(226,229,236)] as CFArray, locations: [0,1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 972), end: CGPoint(x: 512, y: 52), options: [])
ctx.restoreGState()

// Soft shadow under the panes.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0,0,0,0.18))
let leftPane = CGRect(x: 128, y: 148, width: 360, height: 728)
let rightPane = CGRect(x: 536, y: 148, width: 360, height: 728)
for pane in [leftPane, rightPane] {
    ctx.setFillColor(color(248,248,250))
    ctx.addPath(CGPath(roundedRect: pane, cornerWidth: 28, cornerHeight: 28, transform: nil))
    ctx.fillPath()
}
ctx.restoreGState()

func drawStripe(y: CGFloat, height: CGFloat, shade: Double, red: Bool, clip: CGRect) {
    let paneInset: CGFloat = 18
    let rect = CGRect(x: clip.minX + paneInset, y: y, width: clip.width - paneInset*2, height: height)
    if red {
        ctx.setFillColor(color(225, 45, 45, 0.86))
    } else {
        ctx.setFillColor(color(shade, shade, shade))
    }
    ctx.fill(rect)
}

// Top part of both files: identical grey-scale "distribution" bands.
let bands: [(CGFloat, CGFloat, Double)] = [
    (778, 76, 120), (700, 62, 196), (648, 38, 92), (598, 38, 164),
    (548, 38, 132), (508, 26, 184)
]
for (y,h,shade) in bands {
    drawStripe(y: y, height: h, shade: shade, red: false, clip: leftPane)
    drawStripe(y: y, height: h, shade: shade, red: false, clip: rightPane)
}
// A differing band highlighted red in both panes.
drawStripe(y: 452, height: 42, shade: 0, red: true, clip: leftPane)
drawStripe(y: 452, height: 42, shade: 0, red: true, clip: rightPane)

// Dark "byte value" columns sticking through the bands.
let columns: [(CGFloat, CGFloat, CGFloat)] = [
    (168, 540, 250), (205, 648, 806), (246, 452, 800), (292, 508, 690),
    (338, 598, 900), (381, 700, 790), (427, 548, 930)
]
for (x, y0, y1) in columns {
    let start = max(y0, 168)
    let end = min(y1, 856)
    for pane in [leftPane, rightPane] {
        let px = pane.minX + (x - 128)
        ctx.setFillColor(color(20,20,24,0.92))
        ctx.fill(CGRect(x: px, y: start, width: 7, height: max(0, end - start)))
    }
}
// Right column extra dark byte column at a different x to differentiate slightly.
for pane in [leftPane, rightPane] {
    let px = pane.minX + (430 - 128)
    ctx.setFillColor(color(20,20,24,0.92))
    ctx.fill(CGRect(x: px, y: 508, width: 7, height: 300))
}

// Lower part of the larger left file: all differing/missing region, red tinted.
let lowerBands: [(CGFloat, CGFloat, Double)] = [
    (398, 42, 132), (340, 46, 188), (284, 44, 108), (228, 44, 170), (176, 36, 150)
]
for (y,h,shade) in lowerBands {
    let rect = CGRect(x: leftPane.minX + 18, y: y, width: leftPane.width - 36, height: h)
    ctx.setFillColor(color(215, 55, 55, 0.82))
    ctx.fill(rect)
    // grey core lines to keep the heat-map feel
    ctx.setFillColor(color(shade, shade, shade, 0.28))
    ctx.fill(CGRect(x: rect.minX, y: rect.minY + h*0.35, width: rect.width, height: h*0.3))
}
for (x, y0, y1) in columns {
    let px = leftPane.minX + (x - 128)
    ctx.setFillColor(color(20,20,24,0.85))
    ctx.fill(CGRect(x: px, y: y0 - 280 > 150 ? y0 - 280 : 150, width: 7, height: 280))
}

// Borders.
for pane in [leftPane, rightPane] {
    ctx.setStrokeColor(color(28,28,32))
    ctx.setLineWidth(16)
    ctx.addPath(CGPath(roundedRect: pane.insetBy(dx: 8, dy: 8), cornerWidth: 24, cornerHeight: 24, transform: nil))
    ctx.strokePath()
}

// Highlight the right pane's bottom edge (smaller file ends at half height) with a subtle separator.
ctx.setFillColor(color(236,236,240))
ctx.fill(CGRect(x: rightPane.minX + 18, y: 148 + 18, width: rightPane.width - 36, height: 300))

guard let image = ctx.makeImage() else { exit(2) }
let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { exit(3) }
CGImageDestinationAddImage(dest, image, nil)
if !CGImageDestinationFinalize(dest) { exit(4) }
