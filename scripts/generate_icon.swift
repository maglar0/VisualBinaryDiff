// Generates the 1024x1024 master app icon used to build Resources/AppIcon.icns.
// Usage: swift scripts/generate_icon.swift <output.png>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let colorSpace = CGColorSpaceCreateDeviceRGB()

func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(red: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: a)
}

guard let ctx = CGContext(data: nil,
                          width: size,
                          height: size,
                          bitsPerComponent: 8,
                          bytesPerRow: size * 4,
                          space: colorSpace,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// Standard macOS icon grid: a 824x824 rounded square centered on a transparent
// 1024x1024 canvas.
let backgroundRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let backgroundPath = CGPath(roundedRect: backgroundRect, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Subtle outer shadow inside the transparent margin.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 26, color: color(0, 0, 0, 0.45))
ctx.addPath(backgroundPath)
ctx.setFillColor(color(14, 20, 30))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(backgroundPath)
ctx.clip()

// Deep blue-black gradient with a soft glow at the top.
let backgroundGradient = CGGradient(colorsSpace: colorSpace,
                                    colors: [color(28, 42, 62), color(16, 24, 37), color(8, 12, 20)] as CFArray,
                                    locations: [0, 0.55, 1])!
ctx.drawLinearGradient(backgroundGradient,
                       start: CGPoint(x: 512, y: 924),
                       end: CGPoint(x: 512, y: 100),
                       options: [])
let glow = CGGradient(colorsSpace: colorSpace,
                      colors: [color(67, 130, 220, 0.28), color(67, 130, 220, 0.0)] as CFArray,
                      locations: [0, 1])!
ctx.drawRadialGradient(glow,
                       startCenter: CGPoint(x: 512, y: 880), startRadius: 0,
                       endCenter: CGPoint(x: 512, y: 880), endRadius: 520,
                       options: [])
ctx.addPath(CGPath(roundedRect: backgroundRect.insetBy(dx: 3, dy: 3),
                   cornerWidth: 182, cornerHeight: 182, transform: nil))
ctx.setStrokeColor(color(255, 255, 255, 0.12))
ctx.setLineWidth(5)
ctx.strokePath()
ctx.restoreGState()

// Two top-aligned panes; the right (smaller file) ends higher, leaving the red
// "missing region" at the bottom of the larger left file.
let paneWidth: CGFloat = 282
let paneTop: CGFloat = 808
let leftBottom: CGFloat = 222
let leftHeight = paneTop - leftBottom
let rightHeight: CGFloat = 428
let leftPane = CGRect(x: 204, y: leftBottom, width: paneWidth, height: leftHeight)
let rightPane = CGRect(x: 538, y: paneTop - rightHeight, width: paneWidth, height: rightHeight)
let paneRadius: CGFloat = 30
let rowCount = 76
let rightRowCount = Int(round(Double(rowCount) * Double(rightHeight / leftHeight)))

/// Deterministic synthetic byte-distribution rows: a drifting pair of peaks
/// plus a few crisp single-byte spikes, normalized to a 64 KiB block.
func makeRows(_ count: Int) -> [[Double]] {
    var rows: [[Double]] = []
    for row in 0..<count {
        var counts = [Double](repeating: 0, count: 256)
        let center1 = 128.0 + 82.0 * sin(Double(row) * 0.25 + 0.4)
        let center2 = 128.0 + 95.0 * sin(Double(row) * 0.17 + 2.1)
        let sigma1 = 9.0 + 4.0 * sin(Double(row) * 0.19 + 1.1)
        let sigma2 = 12.0
        for bin in 0..<256 {
            let x = Double(bin)
            let peak1 = exp(-0.5 * pow((x - center1) / sigma1, 2))
            let peak2 = 0.45 * exp(-0.5 * pow((x - center2) / sigma2, 2))
            counts[bin] = 0.04 + peak1 + peak2
        }
        if row % 5 == 1 {
            let spike = Int((Double(row) * 37.0).truncatingRemainder(dividingBy: 256.0))
            counts[spike] += 55.0
        }
        if row % 11 == 4 {
            let spike = Int((Double(row) * 53.0 + 90.0).truncatingRemainder(dividingBy: 256.0))
            counts[spike] += 34.0
        }
        if row % 17 == 8 {
            for bin in 0..<256 { counts[bin] = 1.0 }
        }
        let total = counts.reduce(0, +)
        rows.append(counts.map { $0 / total * 65536.0 })
    }
    return rows
}

let rows = makeRows(rowCount)

func drawHeatmap(pane: CGRect, dataRows: [[Double]], redRows: Set<Int>, redOpacity: Double) {
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: pane, cornerWidth: paneRadius, cornerHeight: paneRadius, transform: nil))
    ctx.clip()
    let rowHeight = pane.height / CGFloat(dataRows.count)
    let columnWidth = pane.width / 256.0
    for (row, counts) in dataRows.enumerated() {
        let y = pane.maxY - CGFloat(row + 1) * rowHeight
        let isRed = redRows.contains(row)
        for bin in 0..<256 {
            let n = counts[bin]
            let brightness = 230.0 * (1.0 - log2(1.0 + n) / 16.0)
            var red = brightness
            var green = brightness
            var blue = min(brightness + 2.0, 250)
            if isRed {
                red = red * (1 - redOpacity) + 230.0 * redOpacity
                green = green * (1 - redOpacity) + 35.0 * redOpacity
                blue = blue * (1 - redOpacity) + 35.0 * redOpacity
            }
            ctx.setFillColor(color(red, green, blue))
            ctx.fill(CGRect(x: pane.minX + CGFloat(bin) * columnWidth,
                            y: y,
                            width: columnWidth + 0.35,
                            height: rowHeight + 0.25))
        }
    }
    ctx.restoreGState()
}

let differingRows: Set<Int> = [21, 22, 23]
let leftRows = rows
let rightRows = Array(rows.prefix(rightRowCount))
drawHeatmap(pane: leftPane, dataRows: leftRows, redRows: differingRows, redOpacity: 0.82)
drawHeatmap(pane: rightPane, dataRows: rightRows, redRows: differingRows, redOpacity: 0.82)

// The larger left file has extra bytes past the end of the smaller right file.
ctx.saveGState()
ctx.addPath(CGPath(roundedRect: leftPane, cornerWidth: paneRadius, cornerHeight: paneRadius, transform: nil))
ctx.clip()
let rowHeight = leftPane.height / CGFloat(rowCount)
for row in rightRowCount..<rowCount {
    let y = leftPane.maxY - CGFloat(row + 1) * rowHeight
    ctx.setFillColor(color(230, 35, 35, 0.82))
    ctx.fill(CGRect(x: leftPane.minX, y: y, width: leftPane.width, height: rowHeight + 0.25))
}
ctx.restoreGState()

// Soft inner rim on the panes.
for pane in [leftPane, rightPane] {
    ctx.addPath(CGPath(roundedRect: pane.insetBy(dx: 1.5, dy: 1.5),
                       cornerWidth: paneRadius - 1.5, cornerHeight: paneRadius - 1.5, transform: nil))
    ctx.setStrokeColor(color(255, 255, 255, 0.35))
    ctx.setLineWidth(3)
    ctx.strokePath()
}

// Light sheen across the top of the icon.
ctx.saveGState()
ctx.addPath(backgroundPath)
ctx.clip()
let sheen = CGGradient(colorsSpace: colorSpace,
                       colors: [color(255, 255, 255, 0.08), color(255, 255, 255, 0.0)] as CFArray,
                       locations: [0, 1])!
ctx.drawLinearGradient(sheen,
                       start: CGPoint(x: 512, y: 924),
                       end: CGPoint(x: 512, y: 620),
                       options: [])
ctx.restoreGState()

guard let image = ctx.makeImage() else { exit(2) }
let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
guard let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.png.identifier as CFString, 1, nil) else { exit(3) }
CGImageDestinationAddImage(destination, image, nil)
if !CGImageDestinationFinalize(destination) { exit(4) }
