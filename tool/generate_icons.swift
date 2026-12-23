// Run from the project root on macOS with swift tool/generate_icons.swift.
import AppKit
import ImageIO

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let master = root.appendingPathComponent("tool/fujidine.png")
if CommandLine.arguments.count == 2 {
    let input = URL(fileURLWithPath: CommandLine.arguments[1])
    try FileManager.default.copyItem(at: input, to: master)
}
let source = NSImage(contentsOf: master)!
let original = source.representations[0]
precondition(original.pixelsWide == original.pixelsHigh && original.pixelsWide >= 1024)
print("Source", original.pixelsWide, original.pixelsHigh)

func png(_ size: Int, mac: Bool = false) -> Data {
    let alpha: CGImageAlphaInfo = mac ? .premultipliedLast : .noneSkipLast
    let canvas = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
        bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: alpha.rawValue)!
    canvas.interpolationQuality = .high
    let side = CGFloat(size)
    let inset = mac ? side * 0.1 : 0
    let rect = NSRect(x: inset, y: inset, width: side - 2 * inset, height: side - 2 * inset)
    if mac {
        canvas.addPath(CGPath(roundedRect: rect, cornerWidth: side * 0.18,
                              cornerHeight: side * 0.18, transform: nil))
        canvas.clip()
    }
    canvas.draw(source.cgImage(forProposedRect: nil, context: nil, hints: nil)!, in: rect)
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, canvas.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(destination))
    return data as Data
}

func save(_ data: Data, _ path: String) throws {
    let url = root.appendingPathComponent(path)
    try data.write(to: url, options: .atomic)
    let saved = try Data(contentsOf: url)
    precondition(saved == data)
}

for platform in ["ios", "macos"] {
    let dir = "\(platform)/Runner/Assets.xcassets/AppIcon.appiconset/"
    let json = try Data(contentsOf: root.appendingPathComponent(dir + "Contents.json"))
    let catalog = try JSONSerialization.jsonObject(with: json) as! [String: Any]
    for entry in catalog["images"] as! [[String: String]] {
        let points = Double(entry["size"]!.split(separator: "x")[0])!
        let scale = Double(entry["scale"]!.dropLast())!
        try save(png(Int(points * scale), mac: platform == "macos"), dir + entry["filename"]!)
    }
}
for (density, size) in ["mdpi":48, "hdpi":72, "xhdpi":96, "xxhdpi":144, "xxxhdpi":192] {
    try save(png(size), "android/app/src/main/res/mipmap-\(density)/ic_launcher.png")
}
for size in [192, 512] {
    for prefix in ["Icon-", "Icon-maskable-"] {
        try save(png(size), "web/icons/\(prefix)\(size).png")
    }
}
try save(png(32), "web/favicon.png")
try save(png(256), "linux/runner/app_icon.png")

// ICO directory followed by individually encoded PNG frames.
let sizes = [16, 24, 32, 48, 64, 128, 256]
var ico = Data([0, 0, 1, 0, UInt8(sizes.count), 0])
var frames = Data()
func append32(_ value: Int) {
    var word = UInt32(value).littleEndian
    withUnsafeBytes(of: &word) { ico.append(contentsOf: $0) }
}
for size in sizes {
    let frame = png(size)
    let edge = UInt8(truncatingIfNeeded: size)
    ico.append(contentsOf: [edge, edge, 0, 0, 1, 0, 32, 0])
    append32(frame.count)
    append32(6 + 16 * sizes.count + frames.count)
    frames.append(frame)
}
try save(ico + frames, "windows/runner/resources/app_icon.ico")
