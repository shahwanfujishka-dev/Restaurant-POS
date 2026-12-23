// Run from the repository root with swift tool/generate_launch.swift.
import Foundation
import CoreGraphics
import ImageIO

for scale in 1...3 {
    let side = 192 * scale
    let canvas = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
        bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    canvas.translateBy(x: 0, y: CGFloat(side))
    let factor = CGFloat(side) / 3168
    canvas.scaleBy(x: factor, y: -factor)
    let mark = CGMutablePath()
    mark.move(to: CGPoint(x: 1137, y: 892))
    mark.addCurve(to: CGPoint(x: 1522, y: 767), control1: CGPoint(x: 1196, y: 726), control2: CGPoint(x: 1371, y: 667))
    mark.addCurve(to: CGPoint(x: 1515, y: 1005), control1: CGPoint(x: 1598, y: 843), control2: CGPoint(x: 1592, y: 944))
    mark.addCurve(to: CGPoint(x: 1576, y: 1139), control1: CGPoint(x: 1542, y: 1045), control2: CGPoint(x: 1563, y: 1091))
    mark.addCurve(to: CGPoint(x: 1227, y: 1428), control1: CGPoint(x: 1415, y: 1161), control2: CGPoint(x: 1274, y: 1264))
    mark.addLine(to: CGPoint(x: 1085, y: 1268))
    mark.addCurve(to: CGPoint(x: 881, y: 1078), control1: CGPoint(x: 960, y: 1289), control2: CGPoint(x: 871, y: 1196))
    mark.addCurve(to: CGPoint(x: 1137, y: 892), control1: CGPoint(x: 889, y: 949), control2: CGPoint(x: 1004, y: 865))
    mark.closeSubpath()
    mark.move(to: CGPoint(x: 1250, y: 2443))
    mark.addLine(to: CGPoint(x: 1250, y: 1599))
    mark.addCurve(to: CGPoint(x: 1619, y: 1179), control1: CGPoint(x: 1240, y: 1376), control2: CGPoint(x: 1386, y: 1214))
    mark.addLine(to: CGPoint(x: 2284, y: 1179))
    mark.addCurve(to: CGPoint(x: 2018, y: 1477), control1: CGPoint(x: 2275, y: 1340), control2: CGPoint(x: 2188, y: 1461))
    mark.addLine(to: CGPoint(x: 1725, y: 1478))
    mark.addCurve(to: CGPoint(x: 1572, y: 1674), control1: CGPoint(x: 1616, y: 1480), control2: CGPoint(x: 1562, y: 1562))
    mark.addLine(to: CGPoint(x: 1973, y: 1674))
    mark.addCurve(to: CGPoint(x: 1780, y: 1930), control1: CGPoint(x: 1962, y: 1813), control2: CGPoint(x: 1888, y: 1915))
    mark.addLine(to: CGPoint(x: 1569, y: 1934))
    mark.addLine(to: CGPoint(x: 1569, y: 2176))
    mark.addCurve(to: CGPoint(x: 1250, y: 2443), control1: CGPoint(x: 1568, y: 2349), control2: CGPoint(x: 1454, y: 2462))
    mark.closeSubpath()
    canvas.addPath(mark)
    canvas.setFillColor(gray: 1, alpha: 1)
    canvas.fillPath()
    let suffix = scale == 1 ? "" : "@\(scale)x"
    let url = URL(fileURLWithPath: "ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage\(suffix).png")
    let output = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(output, canvas.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(output))
}
