import SwiftUI
import KeyScribeKit

struct GeneralSettingsView: View {
    @ObservedObject var model: SettingsModel
    var vocabularyShadowed = false
    var pasteLastShadowed = false
    var directMode: Mode?
    var onEditPlainDictation: () -> Void = {}

    private var directTriggers: [Mode.TriggerKey] {
        guard let directMode else { return [] }
        let ignored = Set(TriggerKeyConflicts.redundantTriggers(in: directMode).map(\.index))
        return directMode.triggerKeys.enumerated().filter { !ignored.contains($0.offset) }.map(\.element)
    }
    private var sharedPressStyle: PressStyle? {
        let styles = Set(directTriggers.map(\.effectivePressStyle))
        guard styles.count == 1 else { return nil }
        return styles.first
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Shortcut") {
                    HStack(spacing: 10) {
                        if !directTriggers.isEmpty {
                            ForEach(Array(directTriggers.enumerated()), id: \.offset) { index, trigger in
                                if index > 0 {
                                    Text("or").foregroundStyle(.secondary)
                                }
                                shortcutDisplay(trigger.key)
                            }
                            if let sharedPressStyle {
                                Text(sharedPressStyle.title)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("None")
                                .foregroundStyle(.secondary)
                        }
                        Button("Edit in Modes", action: onEditPlainDictation)
                            .accessibilityLabel("Edit Plain Dictation in Modes")
                            .accessibilityIdentifier(AccessibilityID.Settings.General.editPlainDictation)
                    }
                }
            } header: {
                Text("Plain Dictation")
            } footer: {
                Text(directTriggers.isEmpty
                    ? "Choose a shortcut and how it starts in Modes. Plain Dictation runs whenever no other mode matches on a shortcut it owns."
                    : "Plain Dictation runs whenever no other mode matches on a shortcut it owns.")
            }

            Section("Shortcuts") {
                LabeledContent {
                    ShortcutWell(key: $model.addVocabularyShortcut, profile: .actionChord, accessibilityID: AccessibilityID.Settings.General.addVocabularyShortcut)
                } label: {
                    ShortcutFieldLabel("Add to Vocabulary", shadowed: vocabularyShadowed)
                }
                if vocabularyShadowed { ShadowedHotkeyNote() }
                Text("Opens a panel to add a word or correction. Selected text is filled in for you.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent {
                    ShortcutWell(key: $model.pasteLastShortcut, profile: .actionChord, accessibilityID: AccessibilityID.Settings.General.pasteLastShortcut)
                } label: {
                    ShortcutFieldLabel("Paste last dictation", shadowed: pasteLastShadowed)
                }
                if pasteLastShadowed { ShadowedHotkeyNote() }
                Text("Pastes your most recent dictation result.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Prefer this microphone", selection: $model.inputDeviceUID) {
                    ForEach(model.inputDeviceOptions) { option in
                        Text(option.label).tag(option.id)
                    }
                }
                .accessibilityIdentifier(AccessibilityID.Settings.General.inputDevice)
                Text(model.microphoneStatusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Microphone")
            } footer: {
                Text("Choose one to always use it, or follow your Mac’s current input.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Play dictation sounds", isOn: $model.sounds)
                    .accessibilityIdentifier(AccessibilityID.Settings.General.sounds)
                if model.sounds {
                    LabeledContent("Dictation sounds volume") {
                        Slider(
                            value: $model.soundVolume, in: 0...1,
                            onEditingChanged: model.soundVolumeEditingChanged,
                            minimumValueLabel:
                                Image(systemName: model.soundVolume > 0 ? "speaker.fill" : "speaker.slash.fill"),
                            maximumValueLabel: Image(systemName: "speaker.wave.3.fill"),
                            label: { Text("Dictation sounds volume") })
                            .labelsHidden()
                            .frame(width: SettingsMetrics.volumeSliderWidth)
                            .accessibilityIdentifier(AccessibilityID.Settings.General.soundVolume)
                    }
                }
            } header: {
                Text("Sound feedback")
            } footer: {
                Text("Sounds mark when dictation starts, completes, is canceled, or needs attention. Maximum plays them at full level; your Mac’s output volume still applies.")
            }

            Section {
                Toggle("Keep your Mac awake", isOn: $model.keepDisplayAwake)
                    .accessibilityIdentifier(AccessibilityID.Settings.General.keepDisplayAwake)
                SettingRow(
                    title: "Other audio",
                    help: "Quiet turns playback down; Mute silences it. This also applies while replies and answers are read aloud.",
                    combinesAccessibilityChildren: false
                ) {
                    Picker("Other audio", selection: $model.otherAudio) {
                        Text("Quiet").tag(OtherAudio.quiet)
                        Text("Mute").tag(OtherAudio.mute)
                        Text("Unchanged").tag(OtherAudio.unchanged)
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier(AccessibilityID.Settings.General.otherAudio)
                }
                if model.otherAudio != .unchanged, let output = model.currentOutput {
                    SettingRow(
                        title: "Keep other audio unchanged",
                        result: "On this output: \(output.name)",
                        help: "Turn on only for headphones. Remembered for this output; replies and answers read aloud still lower audio."
                    ) {
                        Toggle("Keep other audio unchanged", isOn: model.leavesUnchanged(output))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .accessibilityIdentifier(AccessibilityID.Settings.General.currentOutputAudio)
                    }
                }
            } header: {
                Text("During dictation")
            }
            .onAppear { model.watchCurrentOutput() }

            Section {
                Picker("Appearance", selection: $model.hudAppearance) {
                    Text("Match System").tag(HUDAppearance.system)
                    Text("Opposite of System").tag(HUDAppearance.opposite)
                    Divider()
                    Text("Light").tag(HUDAppearance.light)
                    Text("Dark").tag(HUDAppearance.dark)
                }
                .accessibilityIdentifier(AccessibilityID.Settings.General.hudAppearance)
            } header: {
                Text("HUD")
            } footer: {
                Text("Opposite of System keeps the HUD easy to spot over apps that match your Mac’s appearance. Every window, including Settings, follows your Mac.")
            }

            Section("Startup") {
                Toggle("Open \(Branding.appName) when you log in", isOn: $model.loadOnLogin)
                    .accessibilityIdentifier(AccessibilityID.Settings.General.loadOnLogin)
            }
        }
        .formStyle(.grouped)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func shortcutDisplay(_ key: String) -> some View {
        if let descriptor = try? KeyDescriptor(parsing: key) {
            KeycapView(descriptor: descriptor)
        } else {
            Text(key)
        }
    }
}

struct ShortcutFieldLabel: View {
    let title: String
    let shadowed: Bool

    init(_ title: String, shadowed: Bool) {
        self.title = title
        self.shadowed = shadowed
    }

    var body: some View {
        HStack(spacing: 5) {
            if shadowed { Circle().fill(.red).frame(width: 7, height: 7) }
            Text(title)
        }
        .accessibilityLabel(shadowed ? "\(title), needs attention" : title)
    }
}

struct ShadowedHotkeyNote: View {
    var body: some View {
        IssueText("A mode (or another shortcut) already uses this — it won’t fire. Pick a unique combo.")
    }
}
