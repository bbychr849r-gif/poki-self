import Darwin
import SwiftUI
import UIKit
import XCTest

/// Hosts SwiftUI views in a dedicated UIWindow for accessibility and layout assertions.
@MainActor
final class TestWindowHost {
    private(set) var window: UIWindow?
    private weak var previousKeyWindow: UIWindow?

    @discardableResult
    func show<V: View>(
        _ view: V,
        style: UIUserInterfaceStyle = .unspecified,
        frame: CGRect? = nil,
        accessibilityEnabled: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first, file: file, line: line)
        if window == nil {
            previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        }
        window?.isHidden = true
        let next = UIWindow(windowScene: scene)
        next.frame = frame ?? scene.screen.bounds
        next.overrideUserInterfaceStyle = style
        if accessibilityEnabled {
            next.rootViewController = UIHostingController(rootView: view.environment(\.accessibilityEnabled, true))
        } else {
            next.rootViewController = UIHostingController(rootView: view)
        }
        next.makeKeyAndVisible()
        next.layoutIfNeeded()
        if accessibilityEnabled {
            UIAccessibility.post(notification: .screenChanged, argument: next.rootViewController?.view)
        }
        window = next
        return next
    }

    func hide() {
        window?.isHidden = true
        window = nil
        previousKeyWindow?.makeKey()
        previousKeyWindow = nil
    }

    static func renderImage(of target: UIWindow) -> UIImage {
        UIGraphicsImageRenderer(bounds: target.bounds).image { _ in
            target.drawHierarchy(in: target.bounds, afterScreenUpdates: true)
        }
    }

    static func settle(for seconds: TimeInterval = 2, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    static func settleAsync(for seconds: TimeInterval = 2, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }
}

/// Shared accessibility tree traversal helpers for SwiftUI / UIKit test windows.
@MainActor
enum TestAccessibility {
    static func allElements(in root: NSObject) -> [NSObject] {
        var pending = [root]
        var found: [NSObject] = []
        var visited = Set<ObjectIdentifier>()
        while let item = pending.popLast() {
            guard visited.insert(ObjectIdentifier(item)).inserted else { continue }
            found.append(item)
            if let view = item as? UIView { pending.append(contentsOf: view.subviews) }
            if let children = item.accessibilityElements {
                pending.append(contentsOf: children.compactMap { $0 as? NSObject })
            }
            let count = item.accessibilityElementCount()
            if count > 0 && count < 1000 {
                for index in 0..<count {
                    if let child = item.accessibilityElement(at: index) as? NSObject {
                        pending.append(child)
                    }
                }
            }
        }
        return found
    }

    static func element(identifier: String, in root: NSObject) -> NSObject? {
        let selector = NSSelectorFromString("accessibilityIdentifier")
        return allElements(in: root).first { item in
            let id = item.responds(to: selector) ? item.perform(selector)?.takeUnretainedValue() as? String : nil
            return id == identifier
        }
    }

    static func value(identifier: String, in root: NSObject) -> String? {
        element(identifier: identifier, in: root)?.accessibilityValue
    }

    static func label(identifier: String, in root: NSObject) -> String? {
        element(identifier: identifier, in: root)?.accessibilityLabel
    }

    static func frame(label: String, in root: NSObject) -> CGRect? {
        allElements(in: root).first { item in
            item.accessibilityLabel == label && !item.accessibilityFrame.isEmpty
        }?.accessibilityFrame
    }

    static func visibleTexts(in root: NSObject) -> [String] {
        var result: [String] = []
        for item in allElements(in: root) {
            if let label = item.accessibilityLabel, !label.isEmpty { result.append(label) }
            if let uiLabel = item as? UILabel, let text = uiLabel.text, !text.isEmpty { result.append(text) }
        }
        return result
    }

    static func labelsAndValues(in root: NSObject) -> [String] {
        var result: [String] = []
        for item in allElements(in: root) {
            if let label = item.accessibilityLabel, !label.isEmpty { result.append(label) }
            if let value = item.accessibilityValue, !value.isEmpty { result.append(value) }
        }
        return result
    }
}

/// Enables UIAccessibility automation for simulator SwiftUI element inspection and restores prior state.
@MainActor
final class AutomationAccessibilityScope {
    private var handle: UnsafeMutableRawPointer?
    private var setEnabled: (@convention(c) (Int32) -> Void)?
    private var previous: Int32?

    init() throws {
        let opened = try XCTUnwrap(dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW))
        handle = opened
        let isEnabled = unsafeBitCast(
            try XCTUnwrap(dlsym(opened, "_AXSAutomationEnabled")),
            to: (@convention(c) () -> Int32).self
        )
        let setter = unsafeBitCast(
            try XCTUnwrap(dlsym(opened, "_AXSSetAutomationEnabled")),
            to: (@convention(c) (Int32) -> Void).self
        )
        setEnabled = setter
        previous = isEnabled()
        setter(1)
    }

    func restore() {
        if let previous {
            setEnabled?(previous)
        }
        previous = nil
        setEnabled = nil
        if let handle {
            dlclose(handle)
            self.handle = nil
        }
    }
}

/// Shared UIButton / UIMenu inspection helpers for PokiMenu and ModelShortName tests.
@MainActor
enum TestMenuInspector {
    static func menuButton(in root: UIView, identifier: String) -> UIButton? {
        if let button = root as? UIButton,
           button.showsMenuAsPrimaryAction,
           button.accessibilityIdentifier == identifier {
            return button
        }
        for subview in root.subviews {
            if let found = menuButton(in: subview, identifier: identifier) { return found }
        }
        return nil
    }

    static func openedMenu(
        on button: UIButton,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> UIMenu {
        let interaction = try XCTUnwrap(button.contextMenuInteraction, file: file, line: line)
        _ = try XCTUnwrap(button.contextMenuInteraction(interaction, configurationForMenuAtLocation: .zero), file: file, line: line)
        return try XCTUnwrap(button.menu, file: file, line: line)
    }

    static func flatten(_ menu: UIMenu) -> [UIMenuElement] {
        var result: [UIMenuElement] = []
        for child in menu.children {
            result.append(child)
            if let submenu = child as? UIMenu {
                result.append(contentsOf: flatten(submenu))
            }
        }
        return result
    }
}
