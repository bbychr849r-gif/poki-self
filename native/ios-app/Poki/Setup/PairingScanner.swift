import SwiftUI
import VisionKit

/// Scans a Poki pairing QR code (by default `poki://pairing?…` from Poki Setup) with the
/// system's data scanner, so pairing arrives without leaving Poki.
struct PairingScanner: UIViewControllerRepresentable {
    var accepts: (URL) -> Bool = Self.isDevicePairingURL
    var found: (URL) -> Void

    @MainActor static var available: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    nonisolated static func isDevicePairingURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "poki" && url.host()?.lowercased() == "pairing"
    }

    nonisolated static func acceptedURL(from payload: String?, accepts: (URL) -> Bool = isDevicePairingURL) -> URL? {
        guard let payload, let url = URL(string: payload), accepts(url) else { return nil }
        return url
    }

    func makeUIViewController(context: UIViewControllerRepresentableContext<Self>) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced,
                                                recognizesMultipleItems: false, isHighFrameRateTrackingEnabled: false,
                                                isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: UIViewControllerRepresentableContext<Self>) {
        context.coordinator.accepts = accepts
        context.coordinator.found = found
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) { scanner.stopScanning() }

    func makeCoordinator() -> Coordinator { Coordinator(accepts: accepts, found: found) }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var accepts: (URL) -> Bool
        var found: (URL) -> Void
        private var done = false
        init(accepts: @escaping (URL) -> Bool = PairingScanner.isDevicePairingURL, found: @escaping (URL) -> Void) {
            self.accepts = accepts
            self.found = found
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let code) in items {
                guard !done, let url = PairingScanner.acceptedURL(from: code.payloadStringValue, accepts: accepts) else { continue }
                done = true
                scanner.stopScanning()
                found(url)
                return
            }
        }
    }
}

/// The scanner in a sheet, with Cancel.
struct PairingScannerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PairingScanner { url in
                // Scanned here, by the owner, on the pairing page: no second question.
                _ = model.open(link: url, scanned: true)
                dismiss()
            }
            .ignoresSafeArea()
            .navigationTitle(AppLocalization.text("Scan Pairing Code"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                Text("Point the camera at the code Poki Setup shows on your computer.")
                    .font(.allo(.footnote)).foregroundStyle(Color(.secondaryLabel))
                    .multilineTextAlignment(.center).padding()
                    .frame(maxWidth: .infinity).background(.bar)
            }
        }
    }
}
