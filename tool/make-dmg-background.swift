// Generates the DMG background image (1320x800, i.e. 660x400pt @2x):
// teal gradient, soft rings, app title, and a drag-to-Applications hint
// with an arrow between the two icon positions (180,190) and (480,190)
// in Finder window coordinates (origin bottom-left). The instruction line
// sits above the icons (below the version) so it never collides with the
// Finder icon labels underneath the icons.
import AppKit
import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else {
    fputs("usage: make-dmg-background <version> <output.png>\n", stderr)
    exit(1)
}
let version = args[1]
let outputPath = args[2]

let width = 1320
let height = 800
let image = NSImage(size: NSSize(width: width, height: height))
image.lockFocus()

// --- background gradient (deep teal -> blue) ---
let topColor = NSColor(calibratedRed: 0.043, green: 0.455, blue: 0.565, alpha: 1)   // #0B7490-ish
let bottomColor = NSColor(calibratedRed: 0.027, green: 0.278, blue: 0.361, alpha: 1) // deeper
let gradient = NSGradient(colors: [topColor, bottomColor])!
gradient.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 90)

// --- decorative soft rings / circles ---
func ring(_ center: NSPoint, _ radius: CGFloat, _ alpha: CGFloat) {
    let rect = NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
    NSColor.white.withAlphaComponent(alpha).setStroke()
    let path = NSBezierPath(ovalIn: rect)
    path.lineWidth = 26
    path.stroke()
}
ring(NSPoint(x: 1150, y: 640), 230, 0.10)
ring(NSPoint(x: 1150, y: 640), 130, 0.14)
ring(NSPoint(x: 140, y: 120), 170, 0.08)
ring(NSPoint(x: 140, y: 120), 90, 0.12)

// --- runner glyph watermark (top-right) ---
if let symbol = NSImage(systemSymbolName: "figure.run", accessibilityDescription: nil) {
    let rect = NSRect(x: 1010, y: 470, width: 280, height: 280)
    symbol.draw(in: rect, from: NSRect.zero, operation: .sourceOver, fraction: 0.20)
}

func drawText(_ text: String, _ y: CGFloat, _ font: NSFont, _ color: NSColor, _ tracking: CGFloat = 0) {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: style,
        .kern: tracking,
    ]
    let attributed = NSAttributedString(string: text, attributes: attrs)
    let size = attributed.size()
    attributed.draw(with: NSRect(x: (CGFloat(width) - size.width) / 2, y: y, width: size.width, height: size.height), options: [])
}

// Title near the top (y measured from bottom in AppKit)
drawText("Garmin Training Transfer", 648, NSFont.systemFont(ofSize: 44, weight: .bold), .white)
drawText("v\(version)", 606, NSFont.systemFont(ofSize: 24, weight: .semibold),
         NSColor.white.withAlphaComponent(0.75), 2)

// --- arrow between the icon positions ---
// Finder icon centers: (180,210) and (480,210) points => x*2, height - y*2 in image px
let arrowY = CGFloat(height) - 190 * 2 - 10
let arrowLeft: CGFloat = 180 * 2 + 150
let arrowRight: CGFloat = 480 * 2 - 150
NSColor.white.withAlphaComponent(0.85).setFill()
let shaft = NSBezierPath()
shaft.move(to: NSPoint(x: arrowLeft, y: arrowY - 9))
shaft.line(to: NSPoint(x: arrowRight - 46, y: arrowY - 9))
shaft.line(to: NSPoint(x: arrowRight - 46, y: arrowY - 30))
shaft.line(to: NSPoint(x: arrowRight, y: arrowY))
shaft.line(to: NSPoint(x: arrowRight - 46, y: arrowY + 30))
shaft.line(to: NSPoint(x: arrowRight - 46, y: arrowY + 9))
shaft.line(to: NSPoint(x: arrowLeft, y: arrowY + 9))
shaft.close()
shaft.fill()

// Instruction line above the icons, below the version — clear of both
// the version text and the icon labels under the icons.
drawText("Drag GarminTransfer.app onto Applications to install", 552,
         NSFont.systemFont(ofSize: 27, weight: .medium), .white.withAlphaComponent(0.92))

image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else {
    fputs("failed to render PNG\n", stderr)
    exit(1)
}
try! png.write(to: URL(fileURLWithPath: outputPath))
print("wrote \(outputPath)")
