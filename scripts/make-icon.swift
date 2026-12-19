// 生成 AIQuotaBar 图标。沿用蓝紫色底，字母 Q 中的三根柱条代表用量。
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "build/icon"
try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
let canvas: CGFloat = 1024

func render(size: Int, scale: Int) -> CGImage {
    let px = size * scale
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(px) / canvas
    ctx.scaleBy(x: s, y: s)
    ctx.setShouldAntialias(true)

    // 背景：macOS 风格圆角方形，留出标准边距，并带投影。
    let inset: CGFloat = 100
    let rect = CGRect(x: inset, y: inset, width: canvas - 2 * inset, height: canvas - 2 * inset)
    let bg = CGPath(roundedRect: rect, cornerWidth: 230, cornerHeight: 230, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(bg); ctx.setFillColor(CGColor(gray: 0.2, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bg); ctx.clip()
    let colors = [CGColor(red: 0.37, green: 0.27, blue: 0.95, alpha: 1),
                  CGColor(red: 0.05, green: 0.63, blue: 0.86, alpha: 1)] as CFArray
    let grad = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.maxY),
                           end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
    let glow = CGGradient(colorsSpace: space,
                          colors: [CGColor(gray: 1, alpha: 0.22), CGColor(gray: 1, alpha: 0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: rect.midX, y: rect.maxY + 60), startRadius: 0,
                           endCenter: CGPoint(x: rect.midX, y: rect.maxY + 60), endRadius: 700, options: [])
    ctx.restoreGState()

    // 白色圆环和圆头斜笔组成 Q，缩小时加粗并简化柱条。
    let tiny = px <= 32
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -7), blur: 14, color: CGColor(gray: 0, alpha: 0.18))
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
    ctx.setLineWidth(tiny ? 96 : 82)
    ctx.setLineCap(.round)
    ctx.addEllipse(in: CGRect(x: 246, y: 282, width: 500, height: 500))
    ctx.move(to: CGPoint(x: 645, y: 383))
    ctx.addLine(to: CGPoint(x: 768, y: 260))
    ctx.strokePath()
    ctx.restoreGState()

    let bars: [(CGFloat, CGFloat)] = tiny ? [(442, 120), (550, 215)] : [(399, 94), (496, 161), (593, 228)]
    for (index, bar) in bars.enumerated() {
        let width: CGFloat = tiny ? 78 : 63
        let rect = CGRect(x: bar.0 - width / 2, y: 426, width: width, height: bar.1)
        let color = index == bars.count - 1 ? CGColor(red: 0.40, green: 1, blue: 0.88, alpha: 1)
                                             : CGColor(gray: 1, alpha: 0.95)
        ctx.setFillColor(color)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: width / 2, cornerHeight: width / 2, transform: nil))
        ctx.fillPath()
    }
    return ctx.makeImage()!
}

func write(_ img: CGImage, _ name: String) {
    let url = URL(fileURLWithPath: "\(outDir)/\(name)")
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
}

let iconset = "\(outDir)/AppIcon.iconset"
try? FileManager.default.removeItem(atPath: iconset)
try! FileManager.default.createDirectory(atPath: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    write(render(size: size, scale: 1), "AppIcon.iconset/icon_\(size)x\(size).png")
    write(render(size: size, scale: 2), "AppIcon.iconset/icon_\(size)x\(size)@2x.png")
}
write(render(size: 1024, scale: 1), "AppIcon-1024.png")
print("已生成 \(iconset) 与 \(outDir)/AppIcon-1024.png")
