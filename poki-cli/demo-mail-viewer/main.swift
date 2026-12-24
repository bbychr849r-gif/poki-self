import AppKit
import Darwin
import Foundation

struct ParsedEmail {
    var from: String = ""
    var to: String = ""
    var subject: String = "(No Subject)"
    var date: String = ""
    var body: String = ""

    static func parse(filePath: String) -> ParsedEmail {
        guard let raw = try? String(contentsOfFile: filePath, encoding: .utf8) else {
            return ParsedEmail(subject: "Failed to read file", body: filePath)
        }
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let parts = normalized.components(separatedBy: "\n\n")
        let headerBlock = parts.first ?? ""
        let bodyText = parts.dropFirst().joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)

        var email = ParsedEmail(body: bodyText)
        for line in headerBlock.components(separatedBy: "\n") {
            if let idx = line.firstIndex(of: ":") {
                let key = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                let val = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                switch key {
                case "from": email.from = val
                case "to": email.to = val
                case "subject": email.subject = val
                case "date": email.date = val
                default: break
                }
            }
        }
        return email
    }
}

final class DemoMailDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow?
    let emlPath: String
    private var subjectLabel: NSTextField?
    private var fromLabel: NSTextField?
    private var toLabel: NSTextField?
    private var dateLabel: NSTextField?
    private var bodyView: NSTextView?
    private var reloadSignalSource: DispatchSourceSignal?

    init(emlPath: String) {
        self.emlPath = emlPath
    }

    private func applyEmail(_ email: ParsedEmail) {
        window?.title = email.subject
        subjectLabel?.stringValue = email.subject
        fromLabel?.stringValue = "From: \(email.from)"
        toLabel?.stringValue = "To: \(email.to)"
        dateLabel?.stringValue = "Date: \(email.date)"
        bodyView?.string = email.body
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let email = ParsedEmail.parse(filePath: emlPath)
        let rect = NSRect(x: 120, y: 180, width: 640, height: 480)
        let win = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.backgroundColor = NSColor.windowBackgroundColor

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        root.autoresizingMask = [.width, .height]

        let headerView = NSView(frame: NSRect(x: 0, y: 340, width: 640, height: 140))
        headerView.autoresizingMask = [.width, .minYMargin]

        func makeLabel(_ text: String, frame: NSRect, font: NSFont, color: NSColor, id: String) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.frame = frame
            field.font = font
            field.textColor = color
            field.isSelectable = true
            field.setAccessibilityIdentifier(id)
            field.autoresizingMask = [.width]
            return field
        }

        let subject = makeLabel(email.subject, frame: NSRect(x: 24, y: 98, width: 592, height: 28), font: .systemFont(ofSize: 18, weight: .semibold), color: .labelColor, id: "mail.subject")
        let from = makeLabel("From: \(email.from)", frame: NSRect(x: 24, y: 70, width: 592, height: 20), font: .systemFont(ofSize: 13, weight: .medium), color: .labelColor, id: "mail.from")
        let to = makeLabel("To: \(email.to)", frame: NSRect(x: 24, y: 46, width: 592, height: 20), font: .systemFont(ofSize: 13, weight: .regular), color: .secondaryLabelColor, id: "mail.to")
        let date = makeLabel("Date: \(email.date)", frame: NSRect(x: 24, y: 22, width: 592, height: 20), font: .systemFont(ofSize: 12, weight: .regular), color: .secondaryLabelColor, id: "mail.date")

        headerView.addSubview(subject)
        headerView.addSubview(from)
        headerView.addSubview(to)
        headerView.addSubview(date)

        let divider = NSBox(frame: NSRect(x: 20, y: 339, width: 600, height: 1))
        divider.boxType = .separator
        divider.autoresizingMask = [.width, .minYMargin]

        let scroll = NSScrollView(frame: NSRect(x: 20, y: 20, width: 600, height: 308))
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.autoresizingMask = [.width, .height]

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 308))
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = .systemFont(ofSize: 14, weight: .regular)
        textView.textColor = .labelColor
        textView.setAccessibilityIdentifier("mail.body")
        scroll.documentView = textView

        root.addSubview(headerView)
        root.addSubview(divider)
        root.addSubview(scroll)
        win.contentView = root

        self.window = win
        self.subjectLabel = subject
        self.fromLabel = from
        self.toLabel = to
        self.dateLabel = date
        self.bodyView = textView

        applyEmail(email)
        // Order window onscreen in background without activating or stealing focus.
        win.orderBack(nil)

        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.applyEmail(ParsedEmail.parse(filePath: self.emlPath))
        }
        source.resume()
        self.reloadSignalSource = source
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: demo-mail-viewer <path-to-eml>\n", stderr)
    exit(1)
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = DemoMailDelegate(emlPath: args[1])
app.delegate = delegate
app.run()
