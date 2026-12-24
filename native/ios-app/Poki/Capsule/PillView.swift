// Adapted from Element X iOS (https://github.com/element-hq/element-x-ios/tree/21758530da454c65969c6ef159b9ca47b9394a7a,
// ElementX/Sources/Other/Pills/PillView.swift).
// Copyright 2025 Element Creations Ltd. Copyright 2023-2025 New Vector Ltd.
// SPDX-License-Identifier: AGPL-3.0-only. See THIRD_PARTY_NOTICES.md.
// Poki's changes: the app's icon in front of its name, as the home page's pills show an app (the
// owner, 2026-11-13), on a faint ground of the text's own colour, sized from the surrounding font; no
// Compound colours, status emoji or loading context.

import SwiftUI
import UIKit

/// Sizes shared by the attachment, which reserves the room, and the view, which draws in it.
struct PillMetrics {
    let pointSize: CGFloat

    var height: CGFloat { (pointSize * 1.5).rounded() }
    /// The same space around the icon on its three sides: above, below and before it.
    var inset: CGFloat { 3 }
    var icon: CGFloat { height - 2 * inset }
    var iconRadius: CGFloat { icon * 0.225 }
    var labelFont: UIFont {
        let size = (pointSize * 0.88).rounded()
        return Typeface.uiFont(size: size, .semibold) ?? .systemFont(ofSize: size, weight: .semibold)
    }
    var leading: CGFloat { inset }
    var gap: CGFloat { 6 }
    /// After the name: about the room the icon has before it, plus a hair for the round end, so the
    /// name ends as close to the edge as the icon starts (the owner, Nov 21 2026: the right side read
    /// three times wider).
    var trailing: CGFloat { inset + 2 }
    /// Every corner of the ground follows the icon's own (its radius plus the space around it), so
    /// the shape is the same at both ends (the owner, Nov 21 2026: one round end and one square end
    /// read as uneven).
    var radius: CGFloat { iconRadius + inset }

    func size(for text: String) -> CGSize {
        let label = (text as NSString).size(withAttributes: [.font: labelFont]).width.rounded(.up)
        return CGSize(width: leading + icon + gap + label + trailing, height: height)
    }
}

/// An app's capsule: its icon in the Home Screen's shape and its name in the semibold of the home
/// page's pills. The icon is the one on this iPhone, else the one Poki carries, always in its light
/// look. In the message field it sits on a faint ground of the text's colour; in your blue bubble,
/// on a faint white one with a white name.
struct PillView: View {
    let data: PillTextAttachmentData
    @Environment(\.colorScheme) private var scheme

    private var metrics: PillMetrics { PillMetrics(pointSize: data.fontData.pointSize) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: metrics.iconRadius, style: .continuous)
        let ink = data.onAccent ? Color.white : Color(.label)
        let fill = data.onAccent
            ? Color.white.opacity(0.22)
            : (scheme == .dark ? Color.white.opacity(0.13) : Color(.label).opacity(0.08))
        HStack(spacing: metrics.gap) {
            Group {
                if let symbol = data.app.symbol {
                    // A connector: its symbol on Poki's blue, in the icon's shape.
                    Image(systemName: symbol)
                        .font(.system(size: metrics.icon * 0.55, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: metrics.icon, height: metrics.icon)
                        .background(Tint.blue)
                } else if let icon = AppIconStore.shared.icon(data.app.id, dark: false) {
                    Image(uiImage: icon).resizable().interpolation(.high)
                } else {
                    DefaultAppIcon(size: metrics.icon)
                }
            }
            .frame(width: metrics.icon, height: metrics.icon)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
            Text(verbatim: data.label)
                .font(Font(metrics.labelFont))
                .foregroundStyle(ink)
                .lineLimit(1)
        }
        .padding(.leading, metrics.leading)
        .padding(.trailing, metrics.trailing)
        .frame(height: metrics.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(data.onAccent ? Color.white.opacity(0.22) : Color(.label).opacity(0.08),
                    in: RoundedRectangle(cornerRadius: metrics.radius, style: .continuous))
        .accessibilityLabel(Text(verbatim: data.label))
    }

    /// The capsule drawn as a picture, for the field's attachment and the bubble's inline image; each
    /// one drawn once, so a bubble drawn again (a task's progress) does not draw its capsules again.
    @MainActor
    static func image(_ data: PillTextAttachmentData, scale: CGFloat, dark: Bool) -> UIImage? {
        _ = iconChangeObserver
        let key = "\(data.app.id)|\(data.label)|\(data.fontData.pointSize)|\(scale)|\(dark)|\(data.onAccent)"
        // Cache placeholder renders separately so missing icons do not rasterize on every redraw,
        // and clear placeholder entries when `AppIconStore.changed` fires.
        guard data.app.symbol != nil || AppIconStore.shared.icon(data.app.id, dark: false) != nil else {
            drawn[key] = nil
            let id = data.app.id
            if requestedLookups.insert(id).inserted {
                Task { await AppIconStore.shared.load(id) }
            }
            if let cached = placeholderDrawn[key] { return cached }
            let image = draw(data, scale: scale, dark: dark)
            if placeholderDrawn.count > 200 { placeholderDrawn.removeAll() }
            placeholderDrawn[key] = image
            return image
        }
        placeholderDrawn[key] = nil
        if let drawn = drawn[key] { return drawn }
        let image = draw(data, scale: scale, dark: dark)
        if drawn.count > 200 { drawn.removeAll() }
        drawn[key] = image
        return image
    }

    @MainActor private static var drawn: [String: UIImage] = [:]
    @MainActor private static var placeholderDrawn: [String: UIImage] = [:]
    @MainActor private static var requestedLookups: Set<String> = []
    @MainActor private static let iconChangeObserver: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: AppIconStore.changed,
        object: nil,
        queue: .main
    ) { _ in
        MainActor.assumeIsolated {
            placeholderDrawn.removeAll()
            requestedLookups.removeAll()
        }
    }

    @MainActor
    private static func draw(_ data: PillTextAttachmentData, scale: CGFloat, dark: Bool) -> UIImage? {
        let renderer = ImageRenderer(content: PillView(data: data).environment(\.colorScheme, dark ? .dark : .light))
        renderer.scale = scale > 0 ? scale : 3
        renderer.proposedSize = ProposedViewSize(PillMetrics(pointSize: data.fontData.pointSize).size(for: data.label))
        return renderer.uiImage
    }
}
