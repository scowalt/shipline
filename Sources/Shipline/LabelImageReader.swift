import Foundation
import ShiplineCore
import Vision

enum LabelImageReader {
    static let launchArgument = "-scan-image"

    static var launchImage: URL? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: launchArgument), arguments.indices.contains(flag + 1) else { return nil }
        return URL(filePath: arguments[flag + 1])
    }

    static func trackingNumber(in image: URL) async throws -> TrackingNumber? {
        let handler = ImageRequestHandler(image)
        var barcodes = DetectBarcodesRequest()
        barcodes.symbologies = [.code128, .pdf417, .dataMatrix, .qr]
        let codes = (try? await handler.perform(barcodes)) ?? []
        if let number = LabelScan.best(codes.compactMap(\.payloadString)) { return number }
        var text = RecognizeTextRequest()
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = false
        return LabelScan.best(try await handler.perform(text).compactMap { $0.topCandidates(1).first?.string })
    }
}
