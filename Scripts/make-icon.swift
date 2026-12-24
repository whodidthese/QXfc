// 產生 QXfc 的 App Icon。
//
// 用法（在專案根目錄）：
//     swift Scripts/make-icon.swift
//
// 會把各種尺寸的 PNG 與 Contents.json 寫到 QXfc/Support/Assets.xcassets/AppIcon.appiconset。
// 加上 `--preview <png>` 只輸出一張 1024 的預覽圖，不動到專案裡的檔案。
//
// 圖樣：一排由高到低的波形長條，外形同時是一個「播放」三角形，也是一個音效由強到弱的樣子。

import AppKit
import CoreGraphics

/// 在 `size`×`size` 的畫布上畫出圖示。所有尺寸以 1024 為基準等比例縮放。
func drawIcon(size: Int) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let unit = CGFloat(size) / 1024
    context.scaleBy(x: unit, y: unit)
    context.setShouldAntialias(true)
    context.interpolationQuality = .high

    func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(colorSpace: space, components: [
            CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, alpha,
        ])!
    }
    func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
        CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
    }

    // macOS 圖示的標準外框：1024 畫布裡的 824 圓角方形。
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let platePath = CGPath(roundedRect: plate, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // 陰影。
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12 * unit), blur: 28 * unit, color: color(0x000000, alpha: 0.35))
    context.addPath(platePath)
    context.setFillColor(color(0x1C1C20))
    context.fillPath()
    context.restoreGState()

    // 底色：深石墨色，由上往下略暗。
    context.saveGState()
    context.addPath(platePath)
    context.clip()
    context.drawLinearGradient(
        gradient([color(0x3B3B42), color(0x202024), color(0x141417)], [0, 0.55, 1]),
        start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.minY), options: [])
    // 左上的柔光，讓底色有一點層次。
    context.drawRadialGradient(
        gradient([color(0xFF7A33, alpha: 0.22), color(0xFF7A33, alpha: 0)], [0, 1]),
        startCenter: CGPoint(x: 360, y: 560), startRadius: 0,
        endCenter: CGPoint(x: 360, y: 560), endRadius: 520, options: [])
    context.restoreGState()

    // 外框上緣的細亮邊。
    context.saveGState()
    context.addPath(platePath)
    context.clip()
    context.addPath(CGPath(roundedRect: plate.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 184.5, cornerHeight: 184.5, transform: nil))
    context.setLineWidth(3)
    context.replacePathWithStrokedPath()
    context.clip()
    context.drawLinearGradient(
        gradient([color(0xFFFFFF, alpha: 0.22), color(0xFFFFFF, alpha: 0.02)], [0, 1]),
        start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.midY), options: [])
    context.restoreGState()

    // 波形長條。小尺寸用比較少、比較粗的長條，縮小後才看得清楚。
    let small = size <= 32
    let count = small ? 4 : 6
    let barWidth: CGFloat = small ? 84 : 54
    let gap: CGFloat = small ? 40 : 26
    let tallest: CGFloat = 480
    let shortest: CGFloat = small ? 96 : 64
    let total = CGFloat(count) * barWidth + CGFloat(count - 1) * gap
    // 三角形的視覺重心偏左，整組往右挪一點才會看起來置中。
    let left = 512 - total / 2 + 22
    let centerY: CGFloat = 512

    for index in 0..<count {
        let t = CGFloat(index) / CGFloat(count - 1)
        let height = tallest + (shortest - tallest) * t
        let rect = CGRect(x: left + CGFloat(index) * (barWidth + gap), y: centerY - height / 2, width: barWidth, height: height)
        let radius = min(barWidth, height) / 2
        let bar = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -6 * unit), blur: 18 * unit, color: color(0xFF5A1F, alpha: 0.45))
        context.addPath(bar)
        context.setFillColor(color(0xF2541B))
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(bar)
        context.clip()
        // 每一條都用同一段上下漸層（以最高的長條為準），整組的顏色才會連貫。
        context.drawLinearGradient(
            gradient([color(0xFFB45C), color(0xFF7A2E), color(0xEE4B17)], [0, 0.5, 1]),
            start: CGPoint(x: 0, y: centerY + tallest / 2), end: CGPoint(x: 0, y: centerY - tallest / 2), options: [])
        context.restoreGState()
    }

    return context.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
    let representation = NSBitmapImageRep(cgImage: image)
    representation.size = NSSize(width: image.width, height: image.height)
    guard let data = representation.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "make-icon", code: 1, userInfo: [NSLocalizedDescriptionKey: "無法產生 PNG"])
    }
    try data.write(to: url)
}

let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--preview"), index + 1 < arguments.count {
    let size = arguments.firstIndex(of: "--size").flatMap { $0 + 1 < arguments.count ? Int(arguments[$0 + 1]) : nil } ?? 1024
    try writePNG(drawIcon(size: size), to: URL(fileURLWithPath: arguments[index + 1]))
    exit(0)
}

let iconset = URL(fileURLWithPath: "QXfc/Support/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

var entries: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try writePNG(drawIcon(size: pixels), to: iconset.appendingPathComponent(name))
        entries.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
let contents: [String: Any] = ["images": entries, "info": ["author": "xcode", "version": 1]]
let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try json.write(to: iconset.appendingPathComponent("Contents.json"))
print("已寫入 \(entries.count) 張圖示到 \(iconset.path)")
