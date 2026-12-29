// Force RAW development. An embedded thumbnail alone cannot satisfy this check.
import Foundation
import CoreImage
import CoreGraphics

let input = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
guard let raw = CIRAWFilter(imageURL: input) else {
    print("No RAW filter")
    exit(1)
}
guard let image = raw.outputImage else {
    print("No RAW output")
    exit(2)
}
let rect = image.extent
guard rect.width > 0, rect.height > 0, !rect.isInfinite else {
    print("Invalid RAW dimensions")
    exit(3)
}
let scale = min(1, 320 / max(rect.width, rect.height))
let thumb = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
let context = CommandLine.arguments.count > 3 ? CIContext() : CIContext(options: [.useSoftwareRenderer: true])
do {
    try context.writePNGRepresentation(of: thumb, to: output, format: .RGBA8,
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, options: [:])
    print("RAW \(Int(rect.width)) x \(Int(rect.height))")
} catch {
    print("Render failed: \(error)")
    exit(4)
}
