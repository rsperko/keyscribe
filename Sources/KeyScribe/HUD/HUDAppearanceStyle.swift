import AppKit
import KeyScribeKit
import SwiftUI

extension HUDAppearance {
    @MainActor static var systemIsDark: Bool {
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    @MainActor func nsAppearance(
        systemIsDark: Bool = HUDAppearance.systemIsDark,
        increaseContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    ) -> NSAppearance? {
        Self.appearanceName(resolved(systemIsDark: systemIsDark), increaseContrast: increaseContrast)
            .flatMap(NSAppearance.init(named:))
    }

    // A named appearance replaces the inherited one wholesale, so it must carry the high-contrast variant
    // itself or pinning Light/Dark would silently drop Increase Contrast.
    static func appearanceName(_ scheme: Scheme?, increaseContrast: Bool) -> NSAppearance.Name? {
        switch (scheme, increaseContrast) {
        case (nil, _): nil
        case (.light, false): .aqua
        case (.light, true): .accessibilityHighContrastAqua
        case (.dark, false): .darkAqua
        case (.dark, true): .accessibilityHighContrastDarkAqua
        }
    }
}

extension Color {
    static func recording(in scheme: ColorScheme) -> Color {
        scheme == .light ? Color(red: 0.56, green: 0.11, blue: 0.18) : .red
    }
}

struct HUDCardBackground: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    var drawerEdge: VerticalEdge? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        content
            .foregroundStyle(HUDContentForeground.primary)
            .background {
                shape.fill(Color(white: colorScheme == .dark ? 0.14 : 0.96).opacity(0.9))
                    .background(colorScheme == .light ? .thickMaterial : .regularMaterial, in: shape)
                    .overlay(shape.strokeBorder(
                        Color.primary.opacity(contrast == .increased ? 0.5 : 0.2),
                        lineWidth: contrast == .increased ? 1.5 : 1))
                    .shadow(
                        color: .black.opacity(drawerEdge == nil ? 0 : colorScheme == .dark ? 0.35 : 0.12),
                        radius: 3, y: drawerEdge == .top ? -2 : 2)
            }
    }
}

struct HUDPlateBackground: ViewModifier {
    let drawerEdge: VerticalEdge?

    func body(content: Content) -> some View {
        content.modifier(HUDCardBackground(drawerEdge: drawerEdge))
    }
}

struct HUDDrawerBackground: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: HUDDrawerGeometry.radius)
        content
            .foregroundStyle(HUDContentForeground.primary)
            .background(Color(white: colorScheme == .dark ? 0.18 : 0.92).opacity(0.9), in: shape)
            .background(colorScheme == .light ? .regularMaterial : .thickMaterial, in: shape)
            .overlay(shape.strokeBorder(
                Color.primary.opacity(contrast == .increased ? 0.5 : 0.16),
                lineWidth: contrast == .increased ? 1.5 : 1))
    }
}

enum HUDContentForeground: ShapeStyle {
    case primary
    case secondary
    case hint
    case warning

    func resolve(in environment: EnvironmentValues) -> Color {
        let dark = environment.colorScheme == .dark
        if self == .warning {
            return dark ? Color(red: 1, green: 0.72, blue: 0.35) : Color(red: 0.53, green: 0.24, blue: 0)
        }
        if self == .secondary, environment.colorSchemeContrast != .increased {
            return Color(white: dark ? 0.82 : 0.28)
        }
        if self == .hint, environment.colorSchemeContrast != .increased {
            return Color(white: dark ? 0.64 : 0.43)
        }
        return Color(white: dark ? 0.96 : 0.10)
    }
}
