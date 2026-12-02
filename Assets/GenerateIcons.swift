// Run from the PortSwitch project root:
//   swiftc Assets/GenerateIcons.swift -o /tmp/generate_portswitch_icons && /tmp/generate_portswitch_icons
// This emits only Resources/PortSwitch.icns and Resources/PortSwitchStatus.pdf.
import AppKit
import CoreGraphics
import Foundation

// Code-native PortSwitch artwork: a rounded monitor tile with opposing input
// arrows. The status image omits the tile so it remains a proper template-like
// transparent menu-bar glyph.
enum PortSwitchArtwork {
    static let blue = NSColor(calibratedRed: 0.08, green: 0.24, blue: 0.48, alpha: 1)
    static let cyan = NSColor(calibratedRed: 0.20, green: 0.84, blue: 1, alpha: 1)
    static let orange = NSColor(calibratedRed: 1, green: 0.61, blue: 0.22, alpha: 1)

    static func draw(in cg: CGContext, size: CGFloat, appIcon: Bool) {
        cg.saveGState(); defer { cg.restoreGState() }
        cg.setAllowsAntialiasing(true); cg.setShouldAntialias(true)
        let s = size
        if appIcon {
            cg.setFillColor(blue.cgColor)
            cg.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: s, height: s), cornerWidth: s * 0.22, cornerHeight: s * 0.22, transform: nil))
            cg.fillPath()
        }
        let scale = s / 256
        cg.translateBy(x: (appIcon ? 0 : s * 0.06), y: (appIcon ? 0 : s * 0.06))
        let inset = appIcon ? s * 0.20 : s * 0.16
        let monitor = CGRect(x: inset, y: s * 0.31, width: s - inset * 2, height: s * 0.42)
        cg.setStrokeColor(NSColor.white.cgColor); cg.setLineWidth(max(2, 12 * scale)); cg.setLineCap(.round); cg.setLineJoin(.round)
        cg.addPath(CGPath(roundedRect: monitor, cornerWidth: s * 0.045, cornerHeight: s * 0.045, transform: nil)); cg.strokePath()
        cg.move(to: CGPoint(x: s * 0.43, y: s * 0.22)); cg.addLine(to: CGPoint(x: s * 0.57, y: s * 0.22)); cg.strokePath()
        cg.move(to: CGPoint(x: s * 0.50, y: s * 0.22)); cg.addLine(to: CGPoint(x: s * 0.50, y: s * 0.31)); cg.strokePath()

        func arrow(_ color: NSColor, from: CGPoint, to: CGPoint) {
            cg.setStrokeColor(color.cgColor); cg.setFillColor(color.cgColor); cg.setLineWidth(max(2, 11 * scale)); cg.setLineCap(.round); cg.setLineJoin(.round)
            cg.move(to: from); cg.addLine(to: to); cg.strokePath()
            let dx = to.x - from.x, dy = to.y - from.y, len = max(1, hypot(dx, dy)); let ux = dx / len, uy = dy / len
            let px = -uy, py = ux, wing = s * 0.055
            let p1 = CGPoint(x: to.x - ux * wing * 1.4 + px * wing, y: to.y - uy * wing * 1.4 + py * wing)
            let p2 = CGPoint(x: to.x - ux * wing * 1.4 - px * wing, y: to.y - uy * wing * 1.4 - py * wing)
            cg.move(to: to); cg.addLine(to: p1); cg.addLine(to: p2); cg.closePath(); cg.fillPath()
        }
        arrow(cyan, from: CGPoint(x: s * 0.27, y: s * 0.60), to: CGPoint(x: s * 0.40, y: s * 0.60))
        arrow(orange, from: CGPoint(x: s * 0.73, y: s * 0.44), to: CGPoint(x: s * 0.60, y: s * 0.44))
    }

    static func png(size: Int, appIcon: Bool, at url: URL) throws {
        guard let cg = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw NSError(domain: "icons", code: 1) }
        cg.clear(CGRect(x: 0, y: 0, width: size, height: size)); draw(in: cg, size: CGFloat(size), appIcon: appIcon)
        guard let image = cg.makeImage() else { throw NSError(domain: "icons", code: 1) }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .png, properties: [:]) else { throw NSError(domain: "icons", code: 2) }
        try data.write(to: url)
    }

    static func pdf(size: CGFloat, at url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: size, height: size)
        guard let consumer = CGDataConsumer(url: url as CFURL), let cg = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw NSError(domain: "icons", code: 3) }
        cg.beginPDFPage(nil)
        draw(in: cg, size: size, appIcon: false)
        cg.endPDFPage()
        cg.closePDF()
    }
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let resources = root.appendingPathComponent("Resources", isDirectory: true)
try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("PortSwitch-\(ProcessInfo.processInfo.processIdentifier).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }
for (name, px) in [("icon_16x16.png", 16), ("icon_16x16@2x.png", 32), ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64), ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256), ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512), ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024)] {
    try PortSwitchArtwork.png(size: px, appIcon: true, at: iconset.appendingPathComponent(name))
}
try PortSwitchArtwork.pdf(size: 32, at: resources.appendingPathComponent("PortSwitchStatus.pdf"))
let iconURL = resources.appendingPathComponent("PortSwitch.icns")
let task = Process(); task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil"); task.arguments = ["-c", "icns", "-o", iconURL.path, iconset.path]; try task.run(); task.waitUntilExit(); guard task.terminationStatus == 0 else { throw NSError(domain: "icons", code: 4) }
let statusURL = resources.appendingPathComponent("PortSwitchStatus.pdf")
print("Generated \(iconURL.path) and \(statusURL.path)")
