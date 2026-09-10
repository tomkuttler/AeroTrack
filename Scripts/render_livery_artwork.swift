// Rasterize the source vector path into CPU-rendered masks for 3D paint baking.
import AppKit
import Foundation

let args = CommandLine.arguments
guard args.count == 3 else { fatalError("Usage: render_livery_artwork.swift crane-source.svg output-directory") }
let source = try String(contentsOfFile: args[1], encoding: .utf8)
let regex = try NSRegularExpression(pattern: #"<path\s+d="([^"]+)"\s+style="fill:#0a1d3d"#)
let ns = source as NSString
let match = regex.firstMatch(in: source, range: NSRange(location: 0, length: ns.length))!
let data = ns.substring(with: match.range(at: 1))
let lexer = try NSRegularExpression(pattern: #"[a-zA-Z]|[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?"#)
let ds = data as NSString
let tokens = lexer.matches(in: data, range: NSRange(location: 0, length: ds.length)).map { ds.substring(with: $0.range) }
var index = 0
var command = ""
var current = CGPoint.zero
var start = CGPoint.zero
let path = CGMutablePath()
func number() -> CGFloat { defer { index += 1 }; return CGFloat(Double(tokens[index])!) }
func point(relative: Bool) -> CGPoint { let p = CGPoint(x: number(), y: number()); return relative ? CGPoint(x: current.x + p.x, y: current.y + p.y) : p }
while index < tokens.count {
    if tokens[index].first!.isLetter { command = tokens[index]; index += 1 }
    let relative = command == command.lowercased()
    switch command.uppercased() {
    case "M": current = point(relative: relative); start = current; path.move(to: current); command = relative ? "l" : "L"
    case "L": current = point(relative: relative); path.addLine(to: current)
    case "H": let x = number(); current.x = relative ? current.x + x : x; path.addLine(to: current)
    case "V": let y = number(); current.y = relative ? current.y + y : y; path.addLine(to: current)
    case "C": let a = point(relative: relative), b = point(relative: relative), c = point(relative: relative); path.addCurve(to: c, control1: a, control2: b); current = c
    case "Z": path.closeSubpath(); current = start; command = ""
    default: fatalError("Unsupported SVG path command: \(command)")
    }
}
let out = URL(fileURLWithPath: args[2], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for (name, width, height, bounds) in [
    ("crane", 1024, 1024, CGRect(x: -295.034, y: -254.874, width: 425.198, height: 425.198)),
    ("wordmark", 2400, 400, CGRect(x: 413.628, y: -190.1, width: 1772.8, height: 290))
] {
    let bytes = UnsafeMutableRawPointer.allocate(byteCount: width * height * 4, alignment: 16)
    bytes.initializeMemory(as: UInt8.self, repeating: 0, count: width * height * 4)
    let context = CGContext(data: bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.scaleBy(x: CGFloat(width) / bounds.width, y: CGFloat(height) / bounds.height)
    context.translateBy(x: -bounds.minX, y: -bounds.minY)
    context.addPath(path); context.fillPath()
    let image = context.makeImage()!
    let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    try png.write(to: out.appendingPathComponent(name + ".png"))
    // Save raw alpha data so the UV baker can orient it explicitly.
    try Data(bytes: bytes, count: width * height * 4).write(to: out.appendingPathComponent(name + ".rgba"))
    bytes.deallocate()
}

import CoreText
for (name, label, width, height) in [("airbus-wordmark", "AIRBUS", 2200, 400), ("a320", "A320", 1200, 400)] {
    let bytes = UnsafeMutableRawPointer.allocate(byteCount: width * height * 4, alignment: 16)
    bytes.initializeMemory(as: UInt8.self, repeating: 0, count: width * height * 4)
    let context = CGContext(data: bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let text = NSAttributedString(string: label, attributes: [.font: NSFont(name: "HelveticaNeue-Bold", size: 300)!, .foregroundColor: NSColor.white])
    let line = CTLineCreateWithAttributedString(text)
    let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
    let scale = min(CGFloat(width - 20) / bounds.width, CGFloat(height - 30) / bounds.height)
    context.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
    context.scaleBy(x: scale, y: scale)
    context.translateBy(x: -bounds.midX, y: -bounds.midY)
    CTLineDraw(line, context)
    try NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
    try Data(bytes: bytes, count: width * height * 4).write(to: out.appendingPathComponent(name + ".rgba"))
    bytes.deallocate()
}
