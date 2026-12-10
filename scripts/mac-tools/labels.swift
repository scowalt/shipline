import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

struct Barcode {
    var payload: String
    var caption: String
}

struct ShippingLabel {
    var name: String
    var carrier: String
    var lines: [String]
    var barcodes: [Barcode]
}

let labels = [
    ShippingLabel(name: "ups-new", carrier: "UPS GROUND", lines: ["SHIP FROM: RETURNS CENTER", "MEMPHIS TN 38118", "SHIP TO: SCOTT", "NEW YORK NY 10001"], barcodes: [
        Barcode(payload: "42010001", caption: "(420) 10001"),
        Barcode(payload: "1Z4E8V310391234560", caption: "TRACKING #: 1Z 4E8 V31 03 9123 4560"),
    ]),
    ShippingLabel(name: "fedex-tracked", carrier: "FedEx Ground", lines: ["ORIGIN ID: ONTA", "CHINO CA 91708", "TO: SCOTT", "NEW YORK NY 10001"], barcodes: [
        Barcode(payload: "9622000000012345678010000000000001", caption: "TRK# 0000 0000 0001"),
    ]),
    ShippingLabel(name: "dhl-unsupported", carrier: "DHL EXPRESS WORLDWIDE", lines: ["From: KYOTO, JP", "To: SCOTT", "NEW YORK NY 10001 US"], barcodes: [
        Barcode(payload: "9876543213", caption: "WAYBILL 98 7654 3213"),
    ]),
    ShippingLabel(name: "usps-new", carrier: "USPS GROUND ADVANTAGE", lines: ["SCOTT", "NEW YORK NY 10001"], barcodes: [
        Barcode(payload: "42010001\u{1D}9261290000000000012345", caption: "USPS TRACKING # 9261 2900 0000 0000 0123 45"),
    ]),
    ShippingLabel(name: "amazon-not-synced", carrier: "amazon", lines: ["DJT6 A.12", "SCOTT", "NEW YORK NY 10001"], barcodes: [
        Barcode(payload: "TBA123456789012", caption: "TBA123456789012"),
    ]),
]

let width = 1200
let height = 1600
let context = CIContext()

func code128(_ payload: String) -> CGImage {
    let filter = CIFilter.code128BarcodeGenerator()
    filter.message = Data(payload.utf8)
    filter.quietSpace = 10
    let bars = filter.outputImage!
    let scale = min(4, (CGFloat(width) - 80) / bars.extent.width).rounded(.down)
    let image = bars.transformed(by: CGAffineTransform(scaleX: scale, y: 180 / bars.extent.height))
    return context.createCGImage(image, from: image.extent)!
}

func draw(_ text: String, size: CGFloat, weight: NSFont.Weight, at point: CGPoint, in graphics: CGContext) {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: NSColor.black,
    ]))
    graphics.textPosition = point
    CTLineDraw(line, graphics)
}

let output = URL(filePath: CommandLine.arguments.dropFirst().first ?? ".")
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

for label in labels {
    let graphics = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    graphics.setFillColor(.white)
    graphics.fill(CGRect(x: 0, y: 0, width: width, height: height))
    graphics.interpolationQuality = .none
    var y = CGFloat(height) - 120
    draw(label.carrier, size: 72, weight: .heavy, at: CGPoint(x: 60, y: y), in: graphics)
    y -= 100
    for line in label.lines {
        draw(line, size: 40, weight: .regular, at: CGPoint(x: 60, y: y), in: graphics)
        y -= 60
    }
    for barcode in label.barcodes {
        let image = code128(barcode.payload)
        y -= CGFloat(image.height) + 40
        graphics.draw(image, in: CGRect(x: (width - image.width) / 2, y: Int(y), width: image.width, height: image.height))
        y -= 50
        draw(barcode.caption, size: 34, weight: .medium, at: CGPoint(x: 60, y: y), in: graphics)
    }
    let destination = output.appending(path: "\(label.name).png")
    let png = NSBitmapImageRep(cgImage: graphics.makeImage()!).representation(using: .png, properties: [:])!
    try png.write(to: destination)
    print(destination.path)
}
