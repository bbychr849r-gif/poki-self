import CryptoKit
import Foundation
import Photos

/// Receives the file payload from Poki CLI before the tool output reaches the voice session.
struct MacForwardFileReceiver: Sendable {
    // The Mac can configure a higher limit. The phone caps its in-memory JSON transfer.
    static let maxBytes = 25 * 1024 * 1024
    static let maxResponseBytes = 4 * ((maxBytes + 2) / 3) + 128 * 1024

    // Keep the joiner in composed emoji while rejecting other controls and path separators.
    private static let invalidFilenameCharacters = CharacterSet.controlCharacters
        .subtracting(CharacterSet(charactersIn: "\u{200D}"))
        .union(CharacterSet(charactersIn: "/\\:"))

    var requestPhotoAccess: @Sendable () async -> PHAuthorizationStatus = {
        await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    }
    var savePhoto: @Sendable (URL) async throws -> Void = { file in
        try await PHPhotoLibrary.shared().performChanges {
            let asset = PHAssetCreationRequest.forAsset()
            asset.creationDate = Date()
            asset.addResource(with: .photo, fileURL: file, options: nil)
        }
    }

    func receive(_ result: [String: Any], requestedID: String?) async -> MacForwardToolCallResult {
        let invalid = "The file response is incomplete or does not match the requested file. List the Mac files and fetch it again."
        guard let blocks = result["content"] as? [[String: Any]], blocks.count == 1,
              blocks[0]["type"] as? String == "text", let text = blocks[0]["text"] as? String,
              let payload = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        else { return Self.failure(invalid) }

        if result["isError"] as? Bool == true || payload["ok"] as? Bool != true {
            return Self.remoteFailure(payload["errorCode"] as? String)
        }
        guard let id = payload["fileId"] as? String, id == requestedID,
              let name = payload["name"] as? String, !name.isEmpty, !name.hasPrefix("."),
              name == id.split(separator: "/").last.map(String.init),
              name.rangeOfCharacter(from: Self.invalidFilenameCharacters) == nil,
              let size = payload["size"] as? Int, size >= 0,
              let digest = payload["sha256"] as? String, let encoded = payload["contentBase64"] as? String
        else { return Self.failure(invalid) }
        guard size <= Self.maxBytes else { return Self.remoteFailure("file_too_large") }
        guard encoded.utf8.count == 4 * ((size + 2) / 3),
              let bytes = Data(base64Encoded: encoded), bytes.count == size,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest else {
            return Self.failure("File size or SHA-256 verification failed. Nothing was saved. Fetch the file again.")
        }

        let manager = FileManager.default
        let staging = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let staged = staging.appendingPathComponent(name)
        let image = ["png", "jpg", "jpeg", "heic", "heif", "webp", "gif"].contains(staged.pathExtension.lowercased())
        do {
            try manager.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: staging) }
            try bytes.write(to: staged)
            let path: String
            let next: String
            var shareID: String?
            if image {
                let access = await requestPhotoAccess()
                guard access == .authorized || access == .limited else {
                    return Self.failure("Allow Poki to add photos in Settings, then fetch the image again.")
                }
                try await savePhoto(staged)
                path = "Photos/Recently Saved"
                next = "For a send request, open the requested chat and recipient. Select the newly saved photo, verify the attachment, and wait for send approval."
            } else {
                try MacReceivedDocument.store(staging: staging)
                let id = staging.lastPathComponent
                shareID = id
                path = "MacReceivedFiles/\(id)/\(name)"
                next = "For a send or Save to Files request, call share_received_file with this share_id to open the system share sheet. Verify the destination and keep the existing send approval."
            }
            var receipt: [String: Any] = [
                "ok": true, "name": name, "file_type": image ? "image" : "document",
                "saved_to": image ? "photos_latest" : "app_sandbox_share_ready", "path": path, "next_step": next,
            ]
            receipt["share_id"] = shareID
            let json = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
            return MacForwardToolCallResult(text: String(decoding: json, as: UTF8.self), isError: false)
        } catch {
            let advice = image ? "Check available storage and that Photos supports this image." : "Check available storage in Files."
            return Self.failure("Could not save the file. \(advice) Then fetch it again.")
        }
    }

    static func remoteFailure(_ code: String?) -> MacForwardToolCallResult {
        switch code {
        case "access_denied": failure("Access denied. Choose a file in a shared Mac folder.")
        case "file_not_found": failure("File not found. List the shared folder again and select the current file.")
        case "file_too_large": failure("File exceeds the transfer limit. Choose a smaller file (up to 25 MiB on iPhone).")
        case "file_changed": failure("The file changed. Finish saving it on the Mac, then fetch it again.")
        default: failure("Could not read the Mac file. Check that it is available in a shared folder, then try again.")
        }
    }

    private static func failure(_ message: String) -> MacForwardToolCallResult {
        MacForwardToolCallResult(text: "error: \(message)", isError: true)
    }
}
