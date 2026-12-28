// Draws the app icon: a dog-eared page that turned into a dog, in front of a few cards. Usage: swift icon.swift out.png
import AppKit

let side = 1024.0
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Work from the top left, like a design file.
context.translateBy(x: 0, y: side)
context.scaleBy(x: 1, y: -1)

func color(_ hex: Int, _ alpha: Double = 1) -> CGColor {
    CGColor(colorSpace: space, components: [Double(hex >> 16 & 255) / 255, Double(hex >> 8 & 255) / 255, Double(hex & 255) / 255, alpha])!
}
func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
func rounded(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: radius, cornerHeight: radius, transform: nil)
}
/// A shape through `points` with soft corners.
func soft(_ points: [(CGPoint, Double)]) -> CGPath {
    let path = CGMutablePath()
    let (last, first) = (points[points.count - 1].0, points[0].0)
    path.move(to: at((last.x + first.x) / 2, (last.y + first.y) / 2))
    for (index, (point, radius)) in points.enumerated() {
        path.addArc(tangent1End: point, tangent2End: points[(index + 1) % points.count].0, radius: radius)
    }
    path.closeSubpath()
    return path
}
func fill(_ path: CGPath, _ colors: Int..., shadow: (y: Double, blur: Double, alpha: Double)? = nil) {
    context.saveGState()
    if let shadow { context.setShadow(offset: CGSize(width: 0, height: -shadow.y), blur: shadow.blur, color: color(0x3A1A08, shadow.alpha)) }
    context.addPath(path)
    context.setFillColor(color(colors[0]))
    context.fillPath()
    context.restoreGState()
    guard colors.count > 1 else { return }
    context.saveGState()
    context.addPath(path)
    context.clip()
    let box = path.boundingBox
    context.drawLinearGradient(CGGradient(colorsSpace: space, colors: colors.map { color($0) } as CFArray, locations: nil)!,
                               start: at(box.midX, box.minY), end: at(box.midX, box.maxY), options: [])
    context.restoreGState()
}
func turned(_ degrees: Double, around center: CGPoint, _ draw: () -> Void) {
    context.saveGState()
    context.translateBy(x: center.x, y: center.y)
    context.rotate(by: degrees * .pi / 180)
    context.translateBy(x: -center.x, y: -center.y)
    draw()
    context.restoreGState()
}

let tile = rounded(100, 100, 824, 824, 186)
fill(tile, 0xFF8A4C, 0xF0592B, shadow: (10, 24, 0.3))
context.addPath(tile)
context.clip()

// The wall behind: a picture and a video.
turned(-12, around: at(300, 540)) {
    fill(rounded(160, 312, 300, 420, 44), 0xFFD970, 0xFFC13F, shadow: (12, 26, 0.22))
    fill(CGPath(ellipseIn: CGRect(x: 196, y: 350, width: 62, height: 62), transform: nil), 0xFFFDF8)
}
turned(12, around: at(724, 540)) {
    fill(rounded(564, 312, 300, 420, 44), 0x2F8A75, 0x1F6353, shadow: (12, 26, 0.22))
    fill(soft([(at(778, 348), 9), (at(834, 382), 9), (at(778, 416), 9)]), 0xFFFDF8)
}

// The page. Its top corners are folded forward, so they read as ears.
turned(-4, around: at(512, 540)) {
    let (left, right, top, bottom, fold) = (264.0, 760.0, 216.0, 818.0, 158.0)
    fill(soft([(at(left + fold, top), 14), (at(right - fold, top), 14), (at(right, top + fold), 14), (at(right, bottom), 74), (at(left, bottom), 74), (at(left, top + fold), 14)]),
         0xFFFDF8, 0xF7F0E4, shadow: (16, 38, 0.34))
    fill(soft([(at(left + fold + 4, top - 6), 14), (at(left + fold + 14, top + fold + 62), 74), (at(left - 8, top + fold + 4), 14)]), 0x523729, 0x3A261C, shadow: (9, 18, 0.32))
    fill(soft([(at(right - fold - 4, top - 6), 14), (at(right + 8, top + fold + 4), 14), (at(right - fold - 14, top + fold + 62), 74)]), 0x523729, 0x3A261C, shadow: (9, 18, 0.32))

    let ink = 0x2A1B14
    for x in [402.0, 622.0] {
        fill(CGPath(ellipseIn: CGRect(x: x - 38, y: 494, width: 76, height: 86), transform: nil), ink)
        fill(CGPath(ellipseIn: CGRect(x: x + 0, y: 508, width: 26, height: 26), transform: nil), 0xFFFFFF)
    }
    // The tongue is a bookmark.
    fill(soft([(at(474, 694), 4), (at(550, 694), 4), (at(550, 792), 9), (at(512, 758), 4), (at(474, 792), 9)]), 0xFF6B5E, 0xE8423D)
    context.setStrokeColor(color(ink))
    context.setLineWidth(20)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.move(to: at(414, 662))
    context.addQuadCurve(to: at(512, 664), control: at(464, 726))
    context.addQuadCurve(to: at(610, 662), control: at(560, 726))
    context.strokePath()
    fill(soft([(at(450, 576), 30), (at(574, 576), 30), (at(512, 660), 26)]), ink)
}

let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
try rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: CommandLine.arguments[1]))
