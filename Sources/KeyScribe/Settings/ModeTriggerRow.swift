import AppKit
import SwiftUI
import KeyScribeKit

struct ModeTriggerRow: View {
    let mode: Mode
    let onUpdate: (Mode) -> Void
    var label: String = "Start this mode with"
    var accessibilityID: String = AccessibilityID.Mode.Editor.shortcutWell
    @State private var remembered: Mode.TriggerKey?

    var body: some View {
        LabeledContent(label) {
            ShortcutWell(
                key: triggerKey,
                profile: mode.triggerKeys.first?.effectivePressStyle == .doubleTap ? .doubleTapTrigger : .modeTrigger,
                accessibilityID: accessibilityID)
        }
    }

    private var triggerKey: Binding<String> {
        Binding(
            get: { mode.triggerKeys.first?.key ?? "" },
            set: { key in
                var updated = mode
                if let removed = updated.setPrimaryTriggerKey(key, restoring: remembered) { remembered = removed }
                onUpdate(updated)
            })
    }
}

// Pairs with the recorder row but sits in a different container per editor (top-level in the system
// editor, inside the routing disclosure in a normal mode), so callers compose it themselves.
struct PressStyleRow: View {
    let trigger: ModeTrigger

    private var selection: Binding<String> { trigger.pressStyle }
    private var disabled: Bool { trigger.mode.triggerKeys.isEmpty }

    var body: some View {
        if let fileOnly = PressStyle(rawValue: selection.wrappedValue), [.startOnly, .stopOnly].contains(fileOnly) {
            LabeledContent("Press behavior") {
                Text("\(fileOnly.title) · configured in its TOML file")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(AccessibilityID.Mode.Editor.pressStyle)
            }
        } else {
            Picker("Press behavior", selection: selection) {
                Text(PressStyle.holdOrTap.title).tag(PressStyle.holdOrTap.rawValue)
                Text(PressStyle.holdOnly.title).tag(PressStyle.holdOnly.rawValue)
                Text(PressStyle.tapToToggle.title).tag(PressStyle.tapToToggle.rawValue)
                Text(trigger.allowsDoubleTap
                     ? PressStyle.doubleTap.title
                     : "\(PressStyle.doubleTap.title) (single modifier keys only)")
                    .tag(PressStyle.doubleTap.rawValue)
                    .selectionDisabled(!trigger.allowsDoubleTap)
            }
            .disabled(disabled)
            .accessibilityIdentifier(AccessibilityID.Mode.Editor.pressStyle)
        }
        if let unsupported = trigger.mode.triggerKeys.first?.unsupportedPressStyle {
            IssueText(
                "\(unsupported.title) needs a single modifier key, such as Fn or Right-⌘, so this shortcut uses \(PressStyle.holdOrTap.title).",
                severity: .advisory)
            Button("Use \(PressStyle.holdOrTap.title)") { selection.wrappedValue = PressStyle.holdOrTap.rawValue }
                .accessibilityIdentifier(AccessibilityID.Mode.Editor.usePressStyleDefault)
        }
        Text(disabled
            ? "Add a shortcut to choose how it starts."
            : (PressStyle(rawValue: selection.wrappedValue) ?? .holdOrTap).instruction)
            .font(.caption).foregroundStyle(.secondary)
    }
}

struct TriggerConflictLabel: View {
    let conflict: TriggerKeyConflict?
    let mode: Mode

    @ViewBuilder var body: some View {
        if let conflict {
            switch conflict.kind {
            case .collision:
                IssueText(prefix(conflict) + "Also used by \(conflict.modeName) in an overlapping context. When both could apply, a mode without a spoken phrase wins, then the more specific one, then the one listed first.",
                          severity: .advisory)
            case .actionCollision:
                IssueText(prefix(conflict) + "Also used by \(conflict.modeName) for the opposite action. The first registered binding determines whether it starts or stops recording. Use different shortcuts for starting and stopping.",
                          severity: .advisory)
            case .unreachable:
                IssueText(prefix(conflict) + "This shortcut never fires: \(conflict.modeName) already claims the same press, written a different way. Give this mode a different shortcut.",
                          severity: .failure)
            case .triggerUnreachable:
                IssueText(prefix(conflict) + "This shortcut never fires: \(conflict.modeName) already claims the same press, written a different way. Give it a different shortcut; this mode's other start shortcuts still work.",
                          severity: .failure)
            case .masking:
                IssueText(prefix(conflict) + "Pressed on the way into \(conflict.modeName)'s shortcut. Press that one as a single motion, or this mode starts first.",
                          severity: .advisory)
            case .maskedBy:
                IssueText(prefix(conflict) + "Starts with \(Self.display(conflict.key)), which is \(conflict.modeName)'s shortcut. Press this one as a single motion, or \(conflict.modeName) starts first and is then cancelled.",
                          severity: .advisory)
            }
        }
    }

    private static func display(_ key: String) -> String {
        (try? KeyDescriptor(parsing: key))?.displayString ?? key
    }

    private func prefix(_ conflict: TriggerKeyConflict) -> String {
        guard !conflict.triggerKey.isEmpty,
              conflict.triggerKey != mode.triggerKeys.first?.key,
              let descriptor = try? KeyDescriptor(parsing: conflict.triggerKey)
        else { return "" }
        return "\(descriptor.displayString): "
    }
}

struct ExtraTriggersNote: View {
    let mode: Mode

    @ViewBuilder var body: some View {
        if let note = ModeSummary.extraTriggersNote(mode) {
            Label(note, systemImage: "keyboard")
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier(AccessibilityID.Mode.Editor.extraTriggersNote)
        }
    }
}

@MainActor
struct ModeTrigger {
    let mode: Mode
    let allModes: [Mode]
    let onUpdate: (Mode) -> Void

    var conflict: TriggerKeyConflict? {
        TriggerKeyConflicts.conflict(for: mode, in: VoiceCommandTriggers.guarded(allModes))
    }

    var usesMouseShortcut: Bool {
        ModeSummary.triggerDescriptors(mode).contains {
            if case .mouseButton = $0 { return true }
            return false
        }
    }

    var allowsDoubleTap: Bool {
        guard let key = mode.triggerKeys.first?.key else { return false }
        return Mode.TriggerKey.key(key, allows: .doubleTap)
    }

    var pressStyle: Binding<String> {
        Binding(
            get: { mode.triggerKeys.first?.effectivePressStyle.rawValue ?? Mode.TriggerKey.defaultPressStyle },
            set: { style in
                guard !mode.triggerKeys.isEmpty, style != PressStyle.doubleTap.rawValue || allowsDoubleTap else { return }
                var updated = mode
                updated.setPrimaryPressStyle(style)
                onUpdate(updated)
            })
    }
}
