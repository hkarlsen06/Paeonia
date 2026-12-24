// Draws the couple's flower for the Home Screen widget, which can't run Metal, with the app's own
// flower code. scripts/render-flower-pictures compiles and runs it: <metallib> <asset catalog>.
import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

let side = 420
let device = MTLCreateSystemDefaultDevice()!
let library = try device.makeLibrary(URL: URL(fileURLWithPath: CommandLine.arguments[1]))
let catalog = URL(fileURLWithPath: CommandLine.arguments[2])
let renderer = PaywallArrivalBloomRenderer(device: device, library: library)!

let descriptor = MTLTextureDescriptor.texture2DDescriptor(
    pixelFormat: PaywallArrivalBloomRenderer.colorFormat, width: side, height: side, mipmapped: false)
descriptor.usage = [.renderTarget, .shaderRead]
descriptor.storageMode = .shared
let drawn = device.makeTexture(descriptor: descriptor)!
let attachments = PeonyAttachments(for: drawn)!

func picture(of flower: PeonyFlower) -> CGImage {
    let size = CGFloat(side)
    let stage = PeonyStage(
        size: CGSize(width: size, height: size), center: CGPoint(x: size / 2, y: size * 0.47), unit: size * 0.375)
    var buffer: MTLCommandBuffer!
    renderer.draw(flower.bloom(on: stage), into: attachments.pass(into: drawn)) { buffer = $0 }
    buffer.waitUntilCompleted()
    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    drawn.getBytes(&bytes, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
    // The stem has no end, so it fades out, as on the visit screen (`CountdownFlower`).
    let fade = Int(Double(side) * flower.stemFadesAt)
    for row in fade..<side {
        let share = Double(side - row) / Double(side - fade)
        for index in row * side * 4..<(row + 1) * side * 4 { bytes[index] = UInt8(Double(bytes[index]) * share) }
    }
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    return CGContext(
        data: &bytes, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)!.makeImage()!
}

for day in FlowerPicture.days {
    var flower = PeonyFlower(daysLeft: day)
    flower.glow = 0
    let name = FlowerPicture.name(daysLeft: day)
    let folder = catalog.appending(path: "Flower/\(name).imageset")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = CGImageDestinationCreateWithURL(
        folder.appending(path: "\(name).png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(file, picture(of: flower), nil)
    guard CGImageDestinationFinalize(file) else { fatalError("could not write \(name)") }
    try """
    {
      "images" : [
        {
          "filename" : "\(name).png",
          "idiom" : "universal"
        }
      ],
      "info" : {
        "author" : "xcode",
        "version" : 1
      },
      "properties" : {
        "compression-type" : "lossy"
      }
    }

    """.write(to: folder.appending(path: "Contents.json"), atomically: true, encoding: .utf8)
}
print("Drew \(FlowerPicture.days.count) pictures in \(catalog.path)/Flower")
