#!/usr/bin/env swift
import AppKit

let sizes: [(name: String, px: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

let plateColor = color(0xD97757)
let mascotColor = color(0xFBEEE4)

let cells: [(x: Int, y: Int)] = (0..<9).flatMap { x in (0..<6).map { (x, $0) } }
    + [(-1, 2), (-1, 3), (9, 2), (9, 3)]
    + [0, 2, 6, 8].flatMap { x in [(x, 6), (x, 7)] }
let eyes: Set<Int> = [1 * 100 + 2, 7 * 100 + 2]

func mascot(center: NSPoint, unit u: CGFloat, gap: CGFloat) {
    let left = center.x - 11 * u / 2 + u
    let top = center.y + 8 * u / 2
    mascotColor.setFill()
    for (x, y) in cells where !eyes.contains(x * 100 + y) {
        NSRect(x: left + CGFloat(x) * u + gap / 2, y: top - CGFloat(y + 1) * u + gap / 2,
               width: u - gap, height: u - gap).fill()
    }
}

func draw(_ px: Int) -> NSImage {
    let size = CGFloat(px)
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()

    let scale = size / 1024
    let plate = NSBezierPath(roundedRect: NSRect(x: 100 * scale, y: 100 * scale,
                                                 width: 824 * scale, height: 824 * scale),
                             xRadius: 185 * scale, yRadius: 185 * scale)
    plateColor.setFill()
    plate.fill()
    mascot(center: NSPoint(x: 512 * scale, y: 512 * scale), unit: 60 * scale, gap: 9 * scale)

    image.unlockFocus()
    return image
}

let fm = FileManager.default
let dir = "AppIcon.iconset"
try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)

for (name, px) in sizes {
    let image = draw(px)
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { continue }
    try? png.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
}

print("✓ generated \(dir)")
