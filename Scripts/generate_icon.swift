#!/usr/bin/env swift
// Draws Sonique's app icon and writes App/Resources/AppIcon.icon (an Icon Composer document).
//
//     swift Scripts/generate_icon.swift [output.icon]
//
// The icon is a small recorder: a record key and a space bar (Space plays in Sonique) over a dark screen with a
// glowing purple waveform. The screen's pointer is the playhead, reaching up to the space bar. Everything is drawn
// here in code; macOS cuts the outer shape and renders the sizes and the dark, clear and tinted looks from these
// layers.

import AppKit
import SwiftUI

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "App/Resources/AppIcon.icon"
let side: CGFloat = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [
        CGFloat(hex >> 16 & 0xFF) / 255, CGFloat(hex >> 8 & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, alpha,
    ])!
}

// MARK: - Geometry (1024 units, top-left origin)

let margin: CGFloat = 52
let screenRect = CGRect(x: margin, y: side - margin - 566, width: side - margin * 2, height: 566)
let keyTop: CGFloat = margin
let keyHeight: CGFloat = 290
let recordKeyRect = CGRect(x: margin, y: keyTop, width: 304, height: keyHeight)
let spaceKeyRect = CGRect(x: 402, y: keyTop, width: side - margin - 402, height: keyHeight)
/// Corners next to the tile's edge follow its curve, so the rim between them keeps one width (48 to 50 units).
let outerRadius: CGFloat = 210
let screenRadius: CGFloat = 165
let barPitch: CGFloat = 42
/// Two bars right of the middle: on a bar, over the space bar, and clear of the screen's rounded corner.
let playheadX = screenRect.midX + barPitch * 2
let pointerHalfWidth: CGFloat = 124
let innerRadius: CGFloat = 26

func keyPath(_ rect: CGRect, outerCornerOnLeft: Bool) -> CGPath {
    UnevenRoundedRectangle(
        topLeadingRadius: outerCornerOnLeft ? outerRadius : innerRadius,
        bottomLeadingRadius: innerRadius,
        bottomTrailingRadius: innerRadius,
        topTrailingRadius: outerCornerOnLeft ? innerRadius : outerRadius,
        style: .continuous
    ).path(in: rect).cgPath
}

/// The screen with the playhead's pointer growing out of its upper edge.
let screenPath: CGPath = {
    let body = UnevenRoundedRectangle(
        topLeadingRadius: screenRadius, bottomLeadingRadius: outerRadius,
        bottomTrailingRadius: outerRadius, topTrailingRadius: screenRadius, style: .continuous
    ).path(in: screenRect).cgPath
    let base = screenRect.minY
    let tip = base - 138
    let pointer = CGMutablePath()
    pointer.move(to: CGPoint(x: playheadX - pointerHalfWidth, y: base + 40))
    pointer.addLine(to: CGPoint(x: playheadX - pointerHalfWidth, y: base))
    pointer.addCurve(to: CGPoint(x: playheadX - 13, y: tip + 7),
                     control1: CGPoint(x: playheadX - 70, y: base), control2: CGPoint(x: playheadX - 54, y: base - 62))
    pointer.addQuadCurve(to: CGPoint(x: playheadX + 13, y: tip + 7), control: CGPoint(x: playheadX, y: tip - 7))
    pointer.addCurve(to: CGPoint(x: playheadX + pointerHalfWidth, y: base),
                     control1: CGPoint(x: playheadX + 54, y: base - 62), control2: CGPoint(x: playheadX + 70, y: base))
    pointer.addLine(to: CGPoint(x: playheadX + pointerHalfWidth, y: base + 40))
    pointer.closeSubpath()
    return body.union(pointer)
}()

// MARK: - Drawing

func layer(_ draw: (CGContext) -> Void) -> Data {
    let context = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.translateBy(x: 0, y: side)
    context.scaleBy(x: 1, y: -1)
    draw(context)
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

extension CGContext {
    func fill(_ path: CGPath, _ color: CGColor) {
        addPath(path)
        setFillColor(color)
        fillPath()
    }

    /// A top-to-bottom gradient inside `path`.
    func fill(_ path: CGPath, from top: CGColor, to bottom: CGColor, over rect: CGRect? = nil) {
        let rect = rect ?? path.boundingBoxOfPath
        saveGState()
        addPath(path)
        clip()
        drawLinearGradient(CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: nil)!,
                           start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        restoreGState()
    }

    /// A soft shadow. `dy` points down the icon. Core Graphics ignores the flip for shadow offsets.
    func shadow(_ color: CGColor, dy: CGFloat, blur: CGFloat) {
        setShadow(offset: CGSize(width: 0, height: -dy), blur: blur, color: color)
    }

    /// Light or shade along the inside of the edge, as if `path` were cut out of a sheet above it.
    func innerEdge(_ path: CGPath, _ color: CGColor, dy: CGFloat, blur: CGFloat) {
        saveGState()
        addPath(path)
        clip()
        shadow(color, dy: dy, blur: blur)
        let sheet = CGMutablePath()
        sheet.addRect(CGRect(x: -400, y: -400, width: side + 800, height: side + 800))
        sheet.addPath(path)
        addPath(sheet)
        setFillColor(CGColor(gray: 0, alpha: 1))
        fillPath(using: .evenOdd)
        restoreGState()
    }
}

struct KeyColors {
    var top, bottom, side: CGColor
    var highlight: CGColor
    /// Light keys cast a soft blue shadow. Dark keys sit in a black gap instead, where a shadow wouldn't show.
    var shadow, gap: CGColor?
    static let light = KeyColors(top: color(0xFFFFFF), bottom: color(0xE9EAEC), side: color(0xA9BCCB),
                                 highlight: color(0xFFFFFF), shadow: color(0x3E6A8C, 0.40))
    static let dark = KeyColors(top: color(0x4B4D52), bottom: color(0x37393D), side: color(0x1F2023),
                                highlight: color(0xFFFFFF, 0.28), gap: color(0x000000))
}

func keys(_ colors: KeyColors) -> Data {
    layer { context in
        for (rect, left) in [(recordKeyRect, true), (spaceKeyRect, false)] {
            // The gap or shadow under the key, the key's front side, then its top face.
            if let gap = colors.gap {
                context.fill(keyPath(rect.insetBy(dx: -4, dy: 0).offsetBy(dx: 0, dy: 8), outerCornerOnLeft: left), gap)
            }
            context.saveGState()
            if let shadow = colors.shadow { context.shadow(shadow, dy: 12, blur: 24) }
            context.fill(keyPath(rect, outerCornerOnLeft: left), colors.side)
            context.restoreGState()
            let face = keyPath(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - 12),
                               outerCornerOnLeft: left)
            context.fill(face, from: colors.top, to: colors.bottom)
            context.innerEdge(face, colors.highlight, dy: 3, blur: 3)
        }
    }
}

let recordDot = layer { context in
    let center = CGPoint(x: recordKeyRect.midX + 6, y: recordKeyRect.midY)
    let dot = CGPath(ellipseIn: CGRect(x: center.x - 64, y: center.y - 64, width: 128, height: 128), transform: nil)
    context.fill(dot, from: color(0xFF4B3E), to: color(0xE5261F))
    context.innerEdge(dot, color(0x7A0A08, 0.55), dy: 5, blur: 9)
}

/// The screen. Its shadow is blue on the pale tile; on the dark tile that blue would glow, so the dark look uses black.
func screen(shadow: CGColor, outline: CGColor) -> Data {
    layer { context in
        context.saveGState()
        context.shadow(shadow, dy: 12, blur: 28)
        context.fill(screenPath, color(0x1D1F21))
        context.restoreGState()
        context.fill(screenPath, from: color(0x4A4F54), to: color(0x1D1F21), over: screenRect)
        context.innerEdge(screenPath, color(0xB79BE8, 0.32), dy: 5, blur: 16)
        context.addPath(screenPath)
        context.setStrokeColor(outline)
        context.setLineWidth(4)
        context.strokePath()
    }
}

/// Half-heights of the waveform, 0 to 1: a word, a breath, a longer phrase.
let levels: [CGFloat] = [0.30, 0.12, 0.48, 0.90, 0.72, 0.96, 0.44, 0.18, 0.34, 0.62, 0.52, 1.00, 0.78, 0.86, 0.46, 0.66, 0.24, 0.42, 0.16]

/// `glowing` is the normal look. The plain white one is for the tinted and clear looks, where macOS drops the colour.
func waveform(glowing: Bool) -> Data {
    layer { context in
        let width: CGFloat = 20
        let bars = CGMutablePath()
        for (index, level) in levels.enumerated() {
            let x = screenRect.midX + (CGFloat(index) - CGFloat(levels.count - 1) / 2) * barPitch
            if abs(x - playheadX) < 1 { continue }  // the playhead stands here
            let half = max(level * 200, width / 2)
            bars.addRoundedRect(in: CGRect(x: x - width / 2, y: screenRect.midY - half, width: width, height: half * 2),
                                cornerWidth: width / 2, cornerHeight: width / 2)
        }
        if glowing {
            for (blur, alpha) in [(44.0, 0.75), (16.0, 0.9)] {
                context.saveGState()
                context.shadow(color(0x7A2BFF, alpha), dy: 0, blur: blur)
                context.fill(bars, color(0xA65CFF))
                context.restoreGState()
            }
            context.fill(bars, from: color(0xCB94FF), to: color(0x9A4DFF))
        } else {
            context.fill(bars, color(0xFFFFFF))
        }
    }
}

/// The playhead's line runs up the screen into the pointer. A dark halo separates it from the bars.
let playhead = layer { context in
    let line = CGPath(roundedRect: CGRect(x: playheadX - 8, y: screenRect.maxY - 44 - 620, width: 16, height: 620),
                      cornerWidth: 8, cornerHeight: 8, transform: nil)
    context.shadow(color(0x1D1F21), dy: 0, blur: 10)
    context.fill(line, color(0xFFFFFF))
}

// MARK: - The Icon Composer document

let files: [(String, Data)] = [
    ("playhead.png", playhead), ("waveform.png", waveform(glowing: true)), ("waveform-plain.png", waveform(glowing: false)),
    ("screen.png", screen(shadow: color(0x3E6A8C, 0.40), outline: color(0x1B2126))),
    ("screen-dark.png", screen(shadow: color(0x0B0D10, 0.45), outline: color(0x0B0C0D))),
    ("record.png", recordDot),
    ("keys.png", keys(.light)), ("keys-dark.png", keys(.dark)),
]
let document = """
{
  "fill-specializations" : [
    {
      "value" : {
        "linear-gradient" : [
          "extended-srgb:0.85500,0.91400,0.94100,1.00000",
          "extended-srgb:0.70000,0.77000,0.82000,1.00000"
        ]
      }
    },
    {
      "appearance" : "dark",
      "value" : {
        "linear-gradient" : [
          "extended-srgb:0.27000,0.29000,0.31000,1.00000",
          "extended-srgb:0.14000,0.14500,0.15000,1.00000"
        ]
      }
    }
  ],
  "groups" : [
    {
      "layers" : [
        { "glass" : false, "image-name" : "playhead.png", "name" : "playhead" },
        {
          "glass" : false,
          "image-name-specializations" : [
            { "value" : "waveform.png" },
            { "appearance" : "tinted", "value" : "waveform-plain.png" }
          ],
          "name" : "waveform"
        },
        {
          "glass" : false,
          "image-name-specializations" : [
            { "value" : "screen.png" },
            { "appearance" : "dark", "value" : "screen-dark.png" }
          ],
          "name" : "screen"
        }
      ],
      "shadow" : { "kind" : "none", "opacity" : 0 },
      "specular" : false,
      "translucency" : { "enabled" : false, "value" : 0 }
    },
    {
      "layers" : [
        { "glass" : false, "image-name" : "record.png", "name" : "record" },
        {
          "glass" : false,
          "image-name-specializations" : [
            { "value" : "keys.png" },
            { "appearance" : "dark", "value" : "keys-dark.png" }
          ],
          "name" : "keys"
        }
      ],
      "shadow" : { "kind" : "none", "opacity" : 0 },
      "specular" : false,
      "translucency" : { "enabled" : false, "value" : 0 }
    }
  ],
  "supported-platforms" : {
    "squares" : [ "macOS" ]
  }
}

"""

let assets = URL(fileURLWithPath: output).appendingPathComponent("Assets")
let manager = FileManager.default
try manager.createDirectory(at: assets, withIntermediateDirectories: true)
for old in try manager.contentsOfDirectory(at: assets, includingPropertiesForKeys: nil)
where ["png", "svg"].contains(old.pathExtension) {
    try manager.removeItem(at: old)
}
for (name, data) in files { try data.write(to: assets.appendingPathComponent(name)) }
try Data(document.utf8).write(to: URL(fileURLWithPath: output).appendingPathComponent("icon.json"))
print("Wrote \(output)")
