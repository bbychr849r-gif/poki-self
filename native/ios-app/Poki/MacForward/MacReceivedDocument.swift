import Foundation
import UIKit

enum MacReceivedDocument {
    static let shareTool = "share_received_file"
    static let retention: TimeInterval = 24 * 60 * 60

    static var directory: URL {
        AppFiles.support.appendingPathComponent("MacReceivedFiles", isDirectory: true)
    }

    static func removeExpired() {
        let manager = FileManager.default
        let cutoff = Date().addingTimeInterval(-retention)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey]
        guard let folders = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
            guard let info = try? folder.resourceValues(forKeys: keys), info.isDirectory == true,
                  let date = info.contentModificationDate, date <= cutoff else { continue }
            try? manager.removeItem(at: folder)
        }
    }

    static func store(staging: URL) throws {
        let manager = FileManager.default
        var root = directory
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        removeExpired()
        try manager.moveItem(at: staging, to: root.appendingPathComponent(staging.lastPathComponent, isDirectory: true))
    }

    static var definition: [String: Any] {
        [
            "type": "function", "name": shareTool,
            "description": "Open the iPhone system share sheet for one verified document from the paired Mac. Use its share_id when the user asks to share or save it. Opening the sheet does not send the file.",
            "parameters": ["type": "object", "properties": ["share_id": ["type": "string"]],
                           "required": ["share_id"], "additionalProperties": false],
        ]
    }

    @MainActor
    static func present(arguments: String) async -> PhoneAnswer {
        let params = try? JSONDecoder().decode([String: String].self, from: Data(arguments.utf8))
        guard let id = params?["share_id"].flatMap(UUID.init(uuidString:)) else {
            return ("error: Use the share_id from a successful document fetch.", true, nil)
        }
        removeExpired()
        let folder = directory.appendingPathComponent(id.uuidString, isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey]),
              files.count == 1, let file = files.first,
              (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            return ("error: This document is unavailable or has expired. Fetch it again.", true, nil)
        }
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive && $0.keyWindow != nil }?.keyWindow
        guard var presenter = window?.rootViewController else {
            return ("error: Bring Poki to the foreground, then open the share sheet again.", true, nil)
        }
        while let next = presenter.presentedViewController { presenter = next }
        guard !(presenter is UIActivityViewController), !(presenter is UIAlertController),
              !presenter.isBeingDismissed, !presenter.isBeingPresented, presenter.viewIfLoaded?.window != nil else {
            return ("error: Finish the current dialog in Poki, then open the share sheet again.", true, nil)
        }
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        if let anchor = sheet.popoverPresentationController {
            anchor.sourceView = presenter.view
            anchor.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            anchor.permittedArrowDirections = []
        }
        await withCheckedContinuation { continuation in
            presenter.present(sheet, animated: true) { continuation.resume() }
        }
        return ("Share sheet opened for the received document. Choose the requested app and recipient, or Save to Files. Verify the selection and keep the existing send approval. No delivery is confirmed.", false, nil)
    }
}
