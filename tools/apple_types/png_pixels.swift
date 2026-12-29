// Decode saved previews to sRGB in a separate process. Never write pixels to a log.
import Foundation
import CoreGraphics
import ImageIO

let input = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
guard let src = CGImageSourceCreateWithURL(input as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { exit(1) }
let w = image.width
let h = image.height
guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
    bytesPerRow: w*4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    else { exit(2) }
context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
guard let bytes = context.data else { exit(3) }
try Data(bytes: bytes, count: w*h*4).write(to: output)
