// Draws the picture shown when a link to the site is shared: the icon, the name and
// what Huddle is beside the light main screenshot, 1200 × 630, as a PNG (capture.sh makes it
// images/og.jpg).
//
//   swift site/screenshots/og.swift <icon.png> <screenshot.png> <out.png>
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 4,
      let icon = NSImage(contentsOfFile: arguments[1]),
      let shot = NSImage(contentsOfFile: arguments[2]) else {
    FileHandle.standardError.write("usage: og.swift <icon.png> <screenshot.png> <out.png>\n".data(using: .utf8)!)
    exit(2)
}

let width = 1200, height = 630
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let canvas = NSRect(x: 0, y: 0, width: width, height: height)

// Paper white, with the icon's green glowing in from the top left, as on the site.
NSColor(srgbRed: 0.984, green: 0.984, blue: 0.992, alpha: 1).setFill()
canvas.fill()
let glow = NSGradient(colors: [NSColor(srgbRed: 0.24, green: 0.8, blue: 0.33, alpha: 0.22),
                               NSColor(srgbRed: 0.24, green: 0.8, blue: 0.33, alpha: 0)])!
glow.draw(fromCenter: NSPoint(x: 200, y: 560), radius: 0, toCenter: NSPoint(x: 200, y: 560), radius: 620, options: [])

// The window, running off the right edge.
let shotHeight: CGFloat = 580
let shotWidth = shotHeight * shot.size.width / shot.size.height
shot.draw(in: NSRect(x: 500, y: -30, width: shotWidth, height: shotHeight), from: .zero, operation: .sourceOver, fraction: 1)

// The icon, its name and a line about it.
icon.draw(in: NSRect(x: 56, y: 372, width: 168, height: 168), from: .zero, operation: .sourceOver, fraction: 1)
let title: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 82, weight: .bold),
    .foregroundColor: NSColor(srgbRed: 0.114, green: 0.114, blue: 0.122, alpha: 1),
    .kern: -1.6,
]
NSAttributedString(string: "Huddle", attributes: title).draw(at: NSPoint(x: 70, y: 250))
let paragraph = NSMutableParagraphStyle()
paragraph.lineSpacing = 4
let line: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 34, weight: .medium),
    .foregroundColor: NSColor(srgbRed: 0.37, green: 0.37, blue: 0.4, alpha: 1),
    .paragraphStyle: paragraph,
]
NSAttributedString(string: "A native Matrix\nclient for Mac", attributes: line)
    .draw(in: NSRect(x: 72, y: 120, width: 420, height: 120))

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: arguments[3]))
