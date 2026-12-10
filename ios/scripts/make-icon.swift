// Vykreslí ikonu aplikace (1024 × 1024) a barvu úvodní obrazovky do Resources/Assets.xcassets.
//   swift ios/scripts/make-icon.swift
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let assets = root.appendingPathComponent("Resources/Assets.xcassets")
let size: CGFloat = 1024

// Bez průhlednosti (SpringBoard ji u ikon nechce): RGB bez alfa kanálu.
guard let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fatalError("kontext") }

// Pozadí v barvě aplikace, uprostřed nahrávací tlačítko: bílý kruh a červená tečka.
context.setFillColor(CGColor(srgbRed: 0.067, green: 0.067, blue: 0.075, alpha: 1))
context.fill(CGRect(x: 0, y: 0, width: size, height: size))

let center = CGPoint(x: size / 2, y: size / 2)
let ring: CGFloat = 560
let line: CGFloat = 30
context.setStrokeColor(CGColor(srgbRed: 0.949, green: 0.949, blue: 0.953, alpha: 1))
context.setLineWidth(line)
context.strokeEllipse(in: CGRect(x: center.x - (ring - line) / 2, y: center.y - (ring - line) / 2,
                                 width: ring - line, height: ring - line))
let dot: CGFloat = 440
context.setFillColor(CGColor(srgbRed: 0.949, green: 0.282, blue: 0.247, alpha: 1))
context.fillEllipse(in: CGRect(x: center.x - dot / 2, y: center.y - dot / 2, width: dot, height: dot))

let iconDir = assets.appendingPathComponent("AppIcon.appiconset")
try! FileManager.default.createDirectory(at: iconDir, withIntermediateDirectories: true)
let png = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
try! png.write(to: iconDir.appendingPathComponent("icon-1024.png"))
try! """
{
  "images" : [
    { "filename" : "icon-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
""".write(to: iconDir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)

let colorDir = assets.appendingPathComponent("LaunchBackground.colorset")
try! FileManager.default.createDirectory(at: colorDir, withIntermediateDirectories: true)
try! """
{
  "colors" : [
    { "color" : { "color-space" : "srgb", "components" : { "alpha" : "1.000", "blue" : "0x13", "green" : "0x11", "red" : "0x11" } }, "idiom" : "universal" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
""".write(to: colorDir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
try! """
{ "info" : { "author" : "xcode", "version" : 1 } }
""".write(to: assets.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("Ikona: \(iconDir.path)/icon-1024.png")
