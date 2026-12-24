import Foundation
import SwiftUI

enum MacForwardPairingLinkError: Error, Equatable, Sendable {
    case missingURL
    case invalidURL
    case missingCode
    case invalidCode
}

struct MacForwardPairingLink: Equatable, Sendable {
    static let scheme = "poki"
    static let host = "pair-mac"
    private static let maxNameLength = 80

    let endpoint: MacForwardEndpoint
    let code: String
    let macName: String?

    var baseURL: URL {
        var components = URLComponents(url: endpoint.mcpURL, resolvingAgainstBaseURL: false)
        components?.path = ""
        components?.query = nil
        components?.fragment = nil
        return components?.url ?? endpoint.mcpURL
    }

    var displayName: String {
        macName ?? endpoint.displayHost
    }

    static func isPairingLink(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme && url.host()?.lowercased() == host
    }

    static func isValidPairingURL(_ url: URL) -> Bool {
        if case .valid = parse(url) { return true }
        return false
    }

    static func validateEndpoint(from raw: String) -> Result<MacForwardEndpoint, MacForwardPairingLinkError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.missingURL)
        }
        guard !trimmed.utf8.contains(where: { $0 <= 0x20 || $0 == 0x7F }),
              let parsedRawURL = URL(string: trimmed),
              let rawComponents = URLComponents(url: parsedRawURL, resolvingAgainstBaseURL: false),
              isAllowedServerPath(rawComponents.path),
              let endpoint = MacForwardEndpoint(url: parsedRawURL) else {
            return .failure(.invalidURL)
        }
        return .success(endpoint)
    }

    static func normalizeManualCode(_ raw: String) -> Result<String, MacForwardPairingLinkError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(.missingCode)
        }
        guard isValidPairingCode(trimmed) else {
            return .failure(.invalidCode)
        }
        let compact = String(trimmed.filter { $0 != "-" && $0 != " " }).uppercased()
        if compact.count == 12 {
            let first = compact.prefix(4)
            let middle = compact.dropFirst(4).prefix(4)
            let last = compact.suffix(4)
            return .success("\(first)-\(middle)-\(last)")
        }
        return .success(compact)
    }

    static func makeManualLink(
        urlString: String,
        codeString: String,
        macName: String? = nil
    ) -> Result<MacForwardPairingLink, MacForwardPairingLinkError> {
        let endpoint: MacForwardEndpoint
        switch validateEndpoint(from: urlString) {
        case .success(let value):
            endpoint = value
        case .failure(let error):
            return .failure(error)
        }
        let code: String
        switch normalizeManualCode(codeString) {
        case .success(let value):
            code = value
        case .failure(let error):
            return .failure(error)
        }
        return .success(MacForwardPairingLink(
            endpoint: endpoint,
            code: code,
            macName: sanitizeDisplayName(macName)
        ))
    }

    static func parse(_ url: URL) -> MacForwardPairingLinkParseResult {
        guard isPairingLink(url) else {
            return .notPairingLink
        }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func firstValue(_ name: String) -> String? {
            items.first { $0.name == name }?.value
        }

        let endpoint: MacForwardEndpoint
        switch validateEndpoint(from: firstValue("url") ?? "") {
        case .success(let value):
            endpoint = value
        case .failure(let error):
            return .invalid(error)
        }

        let rawCode = firstValue("code")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawCode.isEmpty else {
            return .invalid(.missingCode)
        }
        guard isValidPairingCode(rawCode) else {
            return .invalid(.invalidCode)
        }

        let cleanName = sanitizeDisplayName(firstValue("name"))
        return .valid(MacForwardPairingLink(endpoint: endpoint, code: rawCode, macName: cleanName))
    }

    private static func isAllowedServerPath(_ rawPath: String) -> Bool {
        var normalized = rawPath
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized.isEmpty || normalized == "/" || normalized == "/mcp"
    }

    private static func isValidPairingCode(_ rawCode: String) -> Bool {
        guard !rawCode.utf8.contains(where: { $0 < 0x20 || $0 == 0x7F }) else {
            return false
        }
        let stripped = rawCode.filter { $0 != "-" && $0 != " " }
        guard (4...64).contains(stripped.count) else {
            return false
        }
        return stripped.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
        }
    }

    private static func sanitizeDisplayName(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.unicodeScalars.map { scalar -> Character in
            scalar.value < 0x20 || scalar.value == 0x7F ? " " : Character(scalar)
        }
        let collapsed = String(cleaned)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(maxNameLength))
    }
}

enum MacForwardPairingLinkParseResult: Equatable, Sendable {
    case notPairingLink
    case valid(MacForwardPairingLink)
    case invalid(MacForwardPairingLinkError)
}

enum MacForwardPairingFailure: Equatable, Sendable {
    case link(MacForwardPairingLinkError)
    case codeAlreadyUsed
    case codeExpired
    case codeInvalid
    case rateLimited
    case localNetworkDenied(host: String)
    case unreachable(host: String)
    case redirectBlocked(host: String)
    case invalidResponse
    case rejected
    case storageFailed(host: String)

    static func classify(_ error: Error, fallbackHost: String) -> MacForwardPairingFailure {
        if let linkError = error as? MacForwardPairingLinkError {
            return .link(linkError)
        }
        if let macError = error as? MacForwardError {
            switch macError {
            case .pairingRejected(let code, _):
                switch code {
                case "code_already_used": return .codeAlreadyUsed
                case "expired_code": return .codeExpired
                case "invalid_code", "missing_code": return .codeInvalid
                case "rate_limited": return .rateLimited
                default: return .rejected
                }
            case .localNetworkDenied(let host):
                return .localNetworkDenied(host: host)
            case .unreachable(let host, _):
                return .unreachable(host: host)
            case .redirectBlocked(let host):
                return .redirectBlocked(host: host)
            case .invalidEndpoint:
                return .link(.invalidURL)
            case .protocolError:
                return .invalidResponse
            case .forbidden, .unauthorized, .httpStatus, .unpaired:
                return .rejected
            }
        }
        if MacForwardClient.isLocalNetworkDenied(error) {
            return .localNetworkDenied(host: fallbackHost)
        }
        return .storageFailed(host: fallbackHost)
    }
}

enum MacForwardPairingStatus: Equatable, Sendable {
    case idle
    case pairing(macName: String)
    case connected(macName: String)
    case failed(MacForwardPairingFailure)
}

enum MacForwardPairingCopy {
    static func connectingMessage(macName: String) -> String {
        AppLocalization.text(LocalizedStringResource("Connecting to \(macName)…"))
    }

    static func connectedMessage(macName: String) -> String {
        AppLocalization.text(LocalizedStringResource("Connected to \(macName)"))
    }

    static func failureTitle() -> String {
        AppLocalization.text(LocalizedStringResource("Could Not Connect to Mac"))
    }

    static func failureReason(_ failure: MacForwardPairingFailure) -> String {
        switch failure {
        case .link(.missingURL):
            return AppLocalization.text(LocalizedStringResource("This pairing link is missing the Mac address."))
        case .link(.invalidURL):
            return AppLocalization.text(LocalizedStringResource("This pairing link has an invalid Mac address."))
        case .link(.missingCode):
            return AppLocalization.text(LocalizedStringResource("This pairing link is missing the pairing code."))
        case .link(.invalidCode):
            return AppLocalization.text(LocalizedStringResource("This pairing link has an invalid pairing code."))
        case .codeAlreadyUsed:
            return AppLocalization.text(LocalizedStringResource("This pairing code has already been used. Create a new code on your Mac."))
        case .codeExpired:
            return AppLocalization.text(LocalizedStringResource("This pairing code has expired. Create a new code on your Mac."))
        case .codeInvalid:
            return AppLocalization.text(LocalizedStringResource("This pairing code is not valid. Create a new code on your Mac and try again."))
        case .rateLimited:
            return AppLocalization.text(LocalizedStringResource("Too many pairing attempts. Wait a moment and try again."))
        case .localNetworkDenied:
            return AppLocalization.text(LocalizedStringResource("Local Network access is off for Poki. Turn on Local Network in Settings to find and connect to your Mac."))
        case .unreachable(let host):
            return AppLocalization.text(LocalizedStringResource("Could not connect to Mac at \(host). Make sure Poki CLI is running on the same network."))
        case .redirectBlocked(let host):
            return AppLocalization.text(LocalizedStringResource("Mac at \(host) returned a redirect, which Poki blocks."))
        case .invalidResponse:
            return AppLocalization.text(LocalizedStringResource("Mac returned an invalid pairing response."))
        case .rejected:
            return AppLocalization.text(LocalizedStringResource("Your Mac rejected the pairing request."))
        case .storageFailed(let host):
            return AppLocalization.text(LocalizedStringResource("Could not complete pairing with Mac at \(host)."))
        }
    }

    static func manualFailureReason(_ failure: MacForwardPairingFailure) -> String {
        switch failure {
        case .link(.missingURL):
            return AppLocalization.text(LocalizedStringResource("Enter the Mac service address."))
        case .link(.invalidURL):
            return AppLocalization.text(LocalizedStringResource("Enter a valid Mac service address (http or https)."))
        case .link(.missingCode):
            return AppLocalization.text(LocalizedStringResource("Enter the one-time pairing code from your Mac."))
        case .link(.invalidCode):
            return AppLocalization.text(LocalizedStringResource("The pairing code format is invalid."))
        default:
            return failureReason(failure)
        }
    }

    static func codeFieldBadge(for failure: MacForwardPairingFailure) -> String? {
        switch failure {
        case .codeExpired:
            return AppLocalization.text(LocalizedStringResource("Expired"))
        case .codeAlreadyUsed:
            return AppLocalization.text(LocalizedStringResource("Used"))
        case .codeInvalid, .link(.invalidCode):
            return AppLocalization.text(LocalizedStringResource("Invalid"))
        default:
            return nil
        }
    }
}

struct MacPairingStatusBanner: ViewModifier {
    @Environment(AppModel.self) private var model
    var active = true

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if active, model.voice.macForward.pairingStatus != .idle {
                banner(for: model.voice.macForward.pairingStatus)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.28, bounce: 0.1), value: model.voice.macForward.pairingStatus)
    }

    @ViewBuilder
    private func banner(for status: MacForwardPairingStatus) -> some View {
        HStack(alignment: .center, spacing: 12) {
            statusIcon(for: status)
            statusText(for: status)
            Spacer(minLength: 4)
            if case .pairing = status {
                EmptyView()
            } else {
                Button {
                    model.voice.dismissMacPairingStatus()
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(.secondaryLabel))
                        .frame(width: 28, height: 28)
                        .background(Color(.label).opacity(0.08), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AppLocalization.text("Close"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 460, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.12), radius: 14, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mac.pairing.banner")
    }

    @ViewBuilder
    private func statusIcon(for status: MacForwardPairingStatus) -> some View {
        switch status {
        case .idle:
            EmptyView()
        case .pairing:
            ProgressView()
                .frame(width: 24, height: 24)
        case .connected:
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
                .accessibilityHidden(true)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(.red)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func statusText(for status: MacForwardPairingStatus) -> some View {
        switch status {
        case .idle:
            EmptyView()
        case .pairing(let macName):
            Text(MacForwardPairingCopy.connectingMessage(macName: macName))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color(.label))
                .fixedSize(horizontal: false, vertical: true)
        case .connected(let macName):
            Text(MacForwardPairingCopy.connectedMessage(macName: macName))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color(.label))
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 2) {
                Text(MacForwardPairingCopy.failureTitle())
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(.label))
                Text(MacForwardPairingCopy.failureReason(failure))
                    .font(.footnote)
                    .foregroundStyle(Color(.secondaryLabel))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
