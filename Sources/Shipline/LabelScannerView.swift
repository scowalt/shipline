#if os(iOS)
import AVFoundation
import ShiplineCore
import SwiftUI
import VisionKit

struct LabelScannerView: View {
    let onScan: (TrackingNumber) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var cameraAllowed: Bool?

    static var isSupported: Bool { DataScannerViewController.isSupported }

    var body: some View {
        ZStack(alignment: .bottom) {
            switch cameraAllowed {
            case true?:
                LabelScanner { number in
                    onScan(number)
                    dismiss()
                }
                .ignoresSafeArea()
                Text("Point at the barcode or the number under it")
                    .font(.callout)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: .capsule)
                    .padding(.bottom, 32)
            case false?:
                ContentUnavailableView {
                    Label("Camera Unavailable", systemImage: "camera")
                } description: {
                    Text("Allow Shipline to use the camera in Settings.")
                } actions: {
                    Button("Open Settings") {
                        if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
                    }
                }
            case nil:
                Color.black.ignoresSafeArea()
            }
        }
        .task { cameraAllowed = await AVCaptureDevice.requestAccess(for: .video) }
        .overlay(alignment: .topLeading) {
            Button("Cancel", systemImage: "xmark") { dismiss() }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .padding()
        }
    }
}

private struct LabelScanner: UIViewControllerRepresentable {
    let onScan: (TrackingNumber) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [
                .barcode(symbologies: [.code128, .pdf417, .dataMatrix, .qr]),
                .text(textContentType: .shipmentTrackingNumber),
            ],
            qualityLevel: .accurate,
            recognizesMultipleItems: true,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning, !context.coordinator.finished { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onScan: (TrackingNumber) -> Void
        private(set) var finished = false

        init(onScan: @escaping (TrackingNumber) -> Void) {
            self.onScan = onScan
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            finish(dataScanner, with: allItems)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            finish(dataScanner, with: allItems)
        }

        private func finish(_ dataScanner: DataScannerViewController, with items: [RecognizedItem]) {
            guard !finished, let number = Self.trackingNumber(in: items) else { return }
            finished = true
            dataScanner.stopScanning()
            onScan(number)
        }

        private static func trackingNumber(in items: [RecognizedItem]) -> TrackingNumber? {
            var codes: [String] = []
            var lines: [String] = []
            for item in items {
                switch item {
                case .barcode(let barcode): if let payload = barcode.payloadStringValue { codes.append(payload) }
                case .text(let text): lines.append(text.transcript)
                @unknown default: break
                }
            }
            return LabelScan.best(codes) ?? LabelScan.best(lines)
        }
    }
}
#endif
