import Foundation

// The only path to the HUD: a pending voice-command choice must stay readable, so anything that would
// cover it becomes its status instead.
@MainActor
final class HUDChannel {
    struct Choices {
        var answering: VoiceCommandChoicePrompt?
        var pending: VoiceCommandChoicePrompt?
    }

    private weak var hud: HUDPresenting?
    private(set) var lastPresented: HUDState?
    private var lastHint: HUDHint?
    var choices: @MainActor () -> Choices = { Choices() }

    init(hud: HUDPresenting?) {
        self.hud = hud
    }

    func present(_ state: HUDState, hint: HUDHint? = nil) {
        let shown = shown(state)
        draw(shown, hint: shown == state ? hint : nil)
    }

    func presentIfChanged(_ state: HUDState) {
        let shown = shown(state)
        let hint: HUDHint?
        switch (lastPresented, shown) {
        case (.recording(let mode, _, let latch, _, _), .recording(let nextMode, _, let nextLatch, _, _))
            where mode == nextMode && latch == nextLatch:
            hint = lastHint
        case (.choice(let prompt, .listening(let latch), _), .choice(let next, .listening(let nextLatch), _))
            where prompt == next && latch == nextLatch:
            hint = lastHint
        default:
            hint = nil
        }
        guard shown != lastPresented || hint != lastHint else { return }
        draw(shown, hint: hint)
    }

    func presentLevel(_ level: Float) {
        switch lastPresented {
        case .recording(let mode, _, let latched, let countdown, let agents):
            draw(.recording(mode: mode, level: level, latchedTrigger: latched, countdown: countdown, agents: agents), hint: lastHint)
        case .choice(let prompt, .listening(let latched), _):
            draw(.choice(prompt, status: .listening(latchedTrigger: latched), level: level), hint: lastHint)
        default:
            break
        }
    }

    private var beforeQuiet: (state: HUDState?, hint: HUDHint?)?
    var quiet = false {
        didSet {
            guard quiet != oldValue else { return }
            if quiet {
                beforeQuiet = (lastPresented, lastHint)
            } else if let beforeQuiet {
                lastPresented = beforeQuiet.state
                lastHint = beforeQuiet.hint
                self.beforeQuiet = nil
            }
        }
    }
    var onDraw: ((HUDState) -> Void)?

    private func draw(_ state: HUDState, hint: HUDHint?) {
        lastPresented = state
        lastHint = hint
        if !quiet { hud?.render(state, hint: hint) }
        onDraw?(state)
    }

    func relinquishKeyFocus() {
        if !quiet { hud?.relinquishKeyFocus() }
    }

    func setKeyFocusFree(_ free: Bool) {
        if !quiet { hud?.setKeyFocusFree(free) }
    }

    func refreshHints() {
        if !quiet { hud?.refreshHints() }
    }

    func shown(_ state: HUDState) -> HUDState {
        let choices = choices()
        if let prompt = choices.answering {
            switch state {
            case .recording(_, let level, let latched, _, _):
                return .choice(prompt, status: .listening(latchedTrigger: latched), level: level)
            case .transcribing, .loadingModel, .waitingForFront:
                return .choice(prompt, status: .working)
            default:
                break
            }
        }
        guard let prompt = choices.answering ?? choices.pending else { return state }
        switch state {
        case .hidden, .error, .advisory, .complete(.noSpeech, _, _, _):
            return .choice(prompt, status: Self.choiceWaiting(after: state))
        default:
            return state
        }
    }

    static func choiceWaiting(after state: HUDState?) -> VoiceCommandChoiceStatus {
        switch state {
        case .error(let message, let action, _, _): .waiting(note: message, action: action)
        case .advisory(let message): .waiting(note: message)
        case .complete(.noSpeech, _, _, _): .waiting(note: "No speech detected")
        case .choice(_, .waiting(let note, let heard, let action), _): .waiting(note: note, heard: heard, action: action)
        default: .waiting(note: nil)
        }
    }
}
