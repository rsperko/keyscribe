public enum FieldSecurity: Equatable, Sendable {
    case normal, secure, unknown

    public func joined(with other: FieldSecurity) -> FieldSecurity {
        switch (self, other) {
        case (.secure, _), (_, .secure): return .secure
        case (.unknown, _), (_, .unknown): return .unknown
        case (.normal, .normal): return .normal
        }
    }

    public var keepsTakeLocal: Bool { self != .normal }
}

public struct TargetSnapshot: Equatable, Sendable {
    public var bundleId: String?
    // The exact process that owned focus when the snapshot was taken. Two apps can share a bundle id, so
    // secure-field state, context, and insertion must all be bound to this pid — not just the bundle id.
    // Int32 (not pid_t) keeps KeyScribeKit free of a Darwin dependency; the app passes processIdentifier.
    public var pid: Int32?
    public var focusedWindowId: String?
    public var focusedWindowIsForeign: Bool
    public var fieldSecurity: FieldSecurity
    public var takesNoText: Bool
    public var nothingFocused: Bool

    public init(
        bundleId: String?, pid: Int32? = nil, focusedWindowId: String? = nil, focusedWindowIsForeign: Bool = false,
        fieldSecurity: FieldSecurity = .unknown, takesNoText: Bool = false, nothingFocused: Bool = false
    ) {
        self.bundleId = bundleId
        self.pid = pid
        self.focusedWindowId = focusedWindowId
        self.focusedWindowIsForeign = focusedWindowIsForeign
        self.fieldSecurity = fieldSecurity
        self.takesNoText = takesNoText
        self.nothingFocused = nothingFocused
    }
}

public enum FallbackReason: Equatable, Sendable, CaseIterable {
    case appChanged
    case focusChanged
    case unknownTarget
    case accessibilityDenied
    case secureField
}

public enum TextTarget {
    public static let page = "AXWebArea"

    public static func plainlyTakesNoText(role: String?, valueSettable: Bool?, editableAncestor: Bool?) -> Bool {
        role == page && valueSettable == false && editableAncestor == false
    }

    public static func pastesNothingInto(captured: TargetSnapshot, current: TargetSnapshot) -> Bool {
        captured.takesNoText && current.takesNoText
    }
}

public enum InsertionDecision: Equatable, Sendable {
    case insert
    case clipboardFallback(reason: FallbackReason)
}

public func decideInsertion(captured: TargetSnapshot, current: TargetSnapshot) -> InsertionDecision {
    // Secure fields always divert to concealed clipboard delivery.
    if captured.fieldSecurity == .secure
        || current.fieldSecurity == .secure {
        return .clipboardFallback(reason: .secureField)
    }
    guard let capturedBundle = captured.bundleId else {
        return .clipboardFallback(reason: .unknownTarget)
    }
    guard current.bundleId == capturedBundle else {
        return .clipboardFallback(reason: .appChanged)
    }
    // Require the exact process to match: a same-bundle helper with a different pid is a different target,
    // and a pid known on one side but missing on the other is an indeterminate identity. Both are treated
    // conservatively (divert) rather than inserted on a maybe. Two unknown pids (no pid tracking at all,
    // e.g. a test seam) compare equal and fall through to the bundle/window checks.
    if captured.pid != current.pid {
        return .clipboardFallback(reason: .appChanged)
    }
    if let capturedWindow = captured.focusedWindowId,
       let currentWindow = current.focusedWindowId,
       capturedWindow != currentWindow {
        return .clipboardFallback(reason: .focusChanged)
    }
    return .insert
}

public func pasteLastDivertsToClipboard(
    frontmostBundleId: String?, ownBundleId: String?, accessibilityGranted: Bool
) -> Bool {
    if !accessibilityGranted { return true }
    if let ownBundleId, frontmostBundleId == ownBundleId { return true }
    return false
}

public enum InsertionAction: Equatable, Sendable {
    case paste
    case ax
    case type
    case clipboard
}

public struct ClipboardPaste: Equatable, Sendable {
    public var keystroke: ClipboardKeystroke
    public var settleMs: Int
    // Leave the scratch clipboard readable and unrestored for a guest or remote clipboard agent to fetch.
    public var syncsClipboard: Bool
    // How long the scratch survives after the paste keystroke before the user's clipboard comes back.
    public var restoreMs: Int
    // Restore on the target's first read of the scratch (plus a grace), with `restoreMs` as the backstop.
    public var restoreOnRead: Bool
    public init(keystroke: ClipboardKeystroke = .paste, settleMs: Int = 0, syncsClipboard: Bool = false,
                restoreMs: Int = Settings.Insertion.defaultClipboardRestoreMs, restoreOnRead: Bool = false) {
        self.keystroke = keystroke
        self.settleMs = settleMs
        self.syncsClipboard = syncsClipboard
        self.restoreMs = restoreMs
        self.restoreOnRead = restoreOnRead
    }

    public init(mode: Mode, restoreMs: Int = Settings.Insertion.defaultClipboardRestoreMs,
                restoreOnRead: Bool = false) {
        self.init(keystroke: mode.pasteKeystroke, settleMs: mode.pasteSettleMs,
                  syncsClipboard: mode.syncsClipboard, restoreMs: restoreMs, restoreOnRead: restoreOnRead)
    }
}

public func insertionAction(decision: InsertionDecision, method: Mode.Insertion) -> InsertionAction {
    guard decision == .insert else { return .clipboard }
    switch method {
    case .paste: return .paste
    case .insert: return .ax
    case .type: return .type
    }
}
