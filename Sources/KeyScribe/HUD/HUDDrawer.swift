import AppKit
import KeyScribeKit
import SwiftUI

enum HUDDrawerGeometry {
    static let tuck: CGFloat = 10
    static let inset: CGFloat = 4
    static let gap: CGFloat = 8
    static let padding: CGFloat = 10
    static let radius: CGFloat = 12
    static let scrollGutter: CGFloat = padding

    static var visibleChrome: CGFloat { gap + padding }
    static var chrome: CGFloat { tuck + visibleChrome }

    static func contentWidth(panel: CGFloat) -> CGFloat { panel - 2 * (inset + padding) }

    struct Frames: Equatable {
        let plateY: CGFloat
        let drawerY: CGFloat
        let height: CGFloat
    }

    static func frames(plate: CGFloat, drawer: CGFloat, opensAbove: Bool) -> Frames {
        let height = plate + max(0, drawer - tuck)
        return opensAbove
            ? Frames(plateY: height - plate, drawerY: 0, height: height)
            : Frames(plateY: 0, drawerY: plate - tuck, height: height)
    }
}

private struct HUDDrawerLayout: Layout {
    var opensAbove: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        guard sizes.count == 2 else { return .zero }
        let frames = HUDDrawerGeometry.frames(plate: sizes[0].height, drawer: sizes[1].height, opensAbove: opensAbove)
        return CGSize(width: proposal.width ?? sizes.map(\.width).max() ?? 0, height: frames.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let width = ProposedViewSize(width: bounds.width, height: nil)
        let plate = subviews[0].sizeThatFits(width)
        let drawer = subviews[1].sizeThatFits(width)
        let frames = HUDDrawerGeometry.frames(plate: plate.height, drawer: drawer.height, opensAbove: opensAbove)
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + frames.plateY),
            proposal: ProposedViewSize(width: bounds.width, height: plate.height))
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY + frames.drawerY),
            proposal: ProposedViewSize(width: bounds.width, height: drawer.height))
    }
}

struct HUDDrawer<Plate: View, Content: View>: View {
    let opensAbove: Bool
    let width: CGFloat
    var showsDrawer = true
    @ViewBuilder let plate: Plate
    @ViewBuilder let content: Content

    var body: some View {
        if showsDrawer {
            HUDDrawerLayout(opensAbove: opensAbove) {
                plate.frame(width: width).modifier(HUDPlateBackground(drawerEdge: opensAbove ? .top : .bottom))
                    .zIndex(1)
                    .accessibilitySortPriority(1)
                HUDDrawerSurface(opensAbove: opensAbove, width: width) { content }
            }
            .frame(width: width)
        } else {
            plate.frame(width: width).modifier(HUDPlateBackground(drawerEdge: nil))
        }
    }
}

struct HUDDrawerSurface<Content: View>: View {
    let opensAbove: Bool
    let width: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(width: HUDDrawerGeometry.contentWidth(panel: width), alignment: .leading)
            .padding(opensAbove ? .bottom : .top, HUDDrawerGeometry.tuck + HUDDrawerGeometry.gap)
            .padding(opensAbove ? .top : .bottom, HUDDrawerGeometry.padding)
            .padding(.horizontal, HUDDrawerGeometry.padding)
            .modifier(HUDDrawerBackground())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.HUD.drawer)
            .frame(width: width)
    }
}

struct HUDListScroller<Content: View>: View {
    let height: CGFloat?
    @ViewBuilder let content: Content

    var body: some View {
        if let height {
            ScrollView(.vertical) { content.padding(.trailing, HUDDrawerGeometry.scrollGutter) }
                .scrollIndicators(.visible)
                .frame(height: height)
                .padding(.trailing, -HUDDrawerGeometry.scrollGutter)
        } else {
            content
        }
    }
}

struct HUDListRowContent: Equatable {
    var number: Int?
    var name: String
    var emphasized = false
    var detail: String?
}

enum HUDListRowMetrics {
    static let height: CGFloat = 28
    static let spacing: CGFloat = 2
    static let step: CGFloat = height + spacing
    static let horizontalPadding: CGFloat = 6
    static let verticalPadding: CGFloat = 6
    static let numberWidth: CGFloat = 14
    static let markSize: CGFloat = 16
    static let headingGap: CGFloat = 6
    static let columnGap: CGFloat = 8

    static var nameFont: NSFont { NSFont.systemFont(ofSize: 13) }
    static var detailFont: NSFont { NSFont.systemFont(ofSize: 11) }
    static var headingFont: NSFont { NSFont.systemFont(ofSize: 11, weight: .semibold) }

    static func textWidth(_ row: HUDListRowContent, width: CGFloat) -> CGFloat {
        width - 2 * horizontalPadding - (row.number == nil ? 0 : numberWidth + columnGap)
    }

    static func detailBelow(_ rows: [HUDListRowContent], width: CGFloat) -> Bool {
        rows.contains { row in
            guard let detail = row.detail else { return false }
            return Self.width(row.name, nameFont) + columnGap + Self.width(detail, detailFont) > textWidth(row, width: width)
        }
    }

    static func height(_ row: HUDListRowContent, detailBelow: Bool, width: CGFloat) -> CGFloat {
        let text = textWidth(row, width: width)
        guard let detail = row.detail else {
            return max(height, Self.height(row.name, nameFont, width: text) + 2 * verticalPadding)
        }
        guard detailBelow else { return height }
        let stacked = Self.height(row.name, nameFont, width: text) + 1 + Self.height(detail, detailFont, width: text)
        return max(height, stacked + 2 * verticalPadding)
    }

    static func listHeight(_ rows: [HUDListRowContent], width: CGFloat) -> CGFloat {
        let below = detailBelow(rows, width: width)
        let heights = rows.map { height($0, detailBelow: below, width: width) }
        return heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * spacing
    }

    static func headingHeight(_ heading: String, width: CGFloat) -> CGFloat {
        height(heading, headingFont, width: width - 2 * horizontalPadding)
    }

    private static func width(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    static func height(_ text: String, _ font: NSFont, width: CGFloat) -> CGFloat {
        ceil(NSAttributedString(string: text, attributes: [.font: font]).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
    }
}

struct HUDListRow<Mark: View>: View {
    let content: HUDListRowContent
    var detailBelow = false
    var wrapsName = true
    var highlighted = false
    var warning = false
    var tooltip: String?
    let label: String
    let identifier: String
    var action: (() -> Void)?
    @ViewBuilder var mark: () -> Mark

    var body: some View {
        if let action {
            Button(action: action) { row }
                .buttonStyle(HUDListRowButtonStyle(highlighted: highlighted))
                .help(tooltip ?? "")
                .accessibilityLabel(label)
                .accessibilityIdentifier(identifier)
        } else {
            row
                .background(fill, in: RoundedRectangle(cornerRadius: 6))
                .help(tooltip ?? "")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityIdentifier(identifier)
        }
    }

    private var fill: Color { highlighted ? Color.accentColor.opacity(0.15) : .clear }

    @ViewBuilder private var row: some View {
        Group {
            if detailBelow, content.detail != nil {
                HStack(alignment: .firstTextBaseline, spacing: HUDListRowMetrics.columnGap) {
                    number
                    VStack(alignment: .leading, spacing: 1) {
                        title
                        detail.fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, HUDListRowMetrics.verticalPadding)
            } else {
                HStack(alignment: wrapsName ? .firstTextBaseline : .center, spacing: HUDListRowMetrics.columnGap) {
                    number
                    title.frame(maxWidth: .infinity, alignment: .leading)
                    detail.fixedSize()
                }
                .padding(.vertical, wrapsName ? HUDListRowMetrics.verticalPadding : 0)
            }
        }
        .padding(.horizontal, HUDListRowMetrics.horizontalPadding)
        .frame(maxWidth: .infinity, minHeight: HUDListRowMetrics.height, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var number: some View {
        if let value = content.number {
            Text("\(value)")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .frame(minWidth: HUDListRowMetrics.numberWidth, alignment: .trailing)
        }
    }

    @ViewBuilder private var title: some View {
        let name = Text(content.name).font(.system(size: 13, weight: content.emphasized ? .semibold : .regular))
        HStack(alignment: wrapsName ? .firstTextBaseline : .center, spacing: 6) {
            mark()
            if wrapsName {
                name.fixedSize(horizontal: false, vertical: true)
            } else {
                name.lineLimit(1).truncationMode(.middle)
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let text = content.detail {
            Text(text).font(.system(size: 11))
                .foregroundStyle(warning ? HUDContentForeground.warning : HUDContentForeground.secondary)
        }
    }
}

extension HUDListRow where Mark == EmptyView {
    init(
        content: HUDListRowContent, detailBelow: Bool = false, tooltip: String? = nil, label: String, identifier: String,
        action: (() -> Void)? = nil
    ) {
        self.init(
            content: content, detailBelow: detailBelow, tooltip: tooltip, label: label, identifier: identifier, action: action,
            mark: { EmptyView() })
    }
}

private struct HUDListRowButtonStyle: ButtonStyle {
    let highlighted: Bool

    func makeBody(configuration: Configuration) -> some View {
        HoverFill(pressed: configuration.isPressed, highlighted: highlighted) { configuration.label }
    }
}

private struct HoverFill<Label: View>: View {
    let pressed: Bool
    let highlighted: Bool
    @ViewBuilder let label: Label
    @State private var hovering = false

    var body: some View {
        label
            .background(fill, in: RoundedRectangle(cornerRadius: 6))
            .onHover { hovering = $0 }
    }

    private var fill: Color {
        if highlighted { return Color.accentColor.opacity(0.15) }
        if pressed { return Color.primary.opacity(0.12) }
        return hovering ? Color.primary.opacity(0.06) : .clear
    }
}

struct HUDListHeading: View {
    let text: String
    let first: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(HUDContentForeground.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, first ? 0 : HUDListRowMetrics.headingGap)
            .padding(.horizontal, HUDListRowMetrics.horizontalPadding)
            .accessibilityAddTraits(.isHeader)
    }
}

struct HUDListHint: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(HUDContentForeground.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, HUDListRowMetrics.horizontalPadding)
    }
}

struct HUDChoiceHint: View {
    let hint: VoiceCommandChoicePrompt.Hint
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        text
            .font(.system(size: 11)).foregroundStyle(HUDContentForeground.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, HUDListRowMetrics.horizontalPadding)
            .accessibilityLabel(hint.text)
    }

    private var text: Text {
        guard let shortcut = hint.shortcut, let image = keycap(shortcut) else { return Text(hint.text) }
        return Text("\(hint.lead)\(Text(Image(nsImage: image)).baselineOffset(-3))\(hint.tail)")
    }

    private func keycap(_ shortcut: KeyDescriptor) -> NSImage? {
        guard !shortcut.keycapTokens.isEmpty else { return nil }
        let renderer = ImageRenderer(content: KeycapView(descriptor: shortcut, compact: true).environment(\.colorScheme, colorScheme))
        renderer.scale = displayScale
        return renderer.nsImage
    }
}

struct HUDHintLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(HUDContentForeground.hint)
            .fixedSize()
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text.hasPrefix("Esc ") ? "Escape \(text.dropFirst(4))" : text)
    }
}

struct HUDHeaderText: View, Hashable {
    let primary: String
    let secondary: String?
    var heardExcerpt = false
    var cornerHint: String? = nil
    var hint: HUDHint? = nil
    var reservedDetail: String? = nil

    private struct Measured: Hashable {
        let text: HUDHeaderText
        let width: CGFloat
    }

    @MainActor private static var measured: [Measured: CGFloat] = [:]

    @MainActor static func height(of text: HUDHeaderText, width: CGFloat) -> CGFloat {
        let key = Measured(text: text, width: width)
        if let height = measured[key] { return height }
        if measured.count > 32 { measured.removeAll() }
        let height = ceil(NSHostingView(rootView: text.frame(width: width)).fittingSize.height)
        measured[key] = height
        return height
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HUDState.headerLineSpacing) {
            HStack(alignment: .top, spacing: 8) {
                Text(primary).font(Font(HUDState.titleFont))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let cornerHint {
                    HUDHintLabel(text: hint?.cornerText ?? cornerHint)
                        .offset(x: 6, y: -6)
                        .opacity(hint?.cornerText != nil ? 1 : 0)
                        .accessibilityHidden(hint?.cornerText == nil)
                }
            }
            if let secondary {
                Text(secondary).font(Font(HUDState.statusFont)).foregroundStyle(HUDContentForeground.secondary)
                    .lineLimit(heardExcerpt ? 2 : nil)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let detail = hint?.detailText ?? reservedDetail {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(HUDContentForeground.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                    .opacity(hint?.detailText != nil ? 1 : 0)
                    .accessibilityHidden(hint?.detailText == nil)
            }
        }
    }
}
