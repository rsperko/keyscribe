import Testing
@testable import KeyScribeKit

private func mode(
    _ id: String, enabled: Bool = true, keys: [String] = [],
    phrases: [String] = [], bundles: [String] = [], urlPattern: String? = nil
) -> Mode {
    var m = try! ModeStore.decode(from: "schema_version = 1\nname = \"\(id)\"", id: id)
    m.enabled = enabled
    m.triggerKeys = keys.map { Mode.TriggerKey(key: $0) }
    m.triggerPhrases = phrases
    m.constraints = bundles.map { Mode.Constraint(bundleId: $0, urlPattern: urlPattern) }
    return m
}

private func phaseA(
    _ modes: [Mode], context: RoutingContext, triggerKey: String?, direct: Mode = .direct
) -> Mode? {
    ModeResolver.resolvePhaseA(modes: modes, directFallback: direct, context: context, triggerKey: triggerKey)
}

/// The Direct floor as shipped: `Mode.direct` carries no trigger keys, so it can only catch a press
/// whose key it actually owns. Tests that want the fallback must say which key it owns.
private func directOwning(_ key: String) -> Mode {
    var d = Mode.direct
    d.triggerKeys = [Mode.TriggerKey(key: key)]
    return d
}

struct ModeResolverTests {
    @Test func emptyConstraintsEligibleEverywhere() {
        let plain = mode("plain")
        #expect(ModeResolver.eligibleModes([plain], context: .init(bundleId: "anything")).map(\.id) == ["plain"])
    }

    @Test func appConstrainedEligibleOnlyInThatApp() {
        let email = mode("email", bundles: ["com.apple.mail"])
        #expect(ModeResolver.eligibleModes([email], context: .init(bundleId: "com.apple.mail")).count == 1)
        #expect(ModeResolver.eligibleModes([email], context: .init(bundleId: "com.apple.notes")).isEmpty)
    }

    @Test func disabledModesAreNeverEligible() {
        let off = mode("off", enabled: false)
        #expect(ModeResolver.eligibleModes([off], context: .init()).isEmpty)
    }

    @Test func urlPatternConstrains() {
        let gmail = mode("gmail", bundles: ["com.google.Chrome"], urlPattern: #"mail\.google\.com"#)
        #expect(ModeResolver.eligibleModes([gmail],
            context: .init(bundleId: "com.google.Chrome", url: "https://mail.google.com/u/0")).count == 1)
        #expect(ModeResolver.eligibleModes([gmail],
            context: .init(bundleId: "com.google.Chrome", url: "https://docs.google.com")).isEmpty)
    }

    @Test func bundlePrefixConstrains() {
        var ide = mode("ide")
        ide.constraints = [Mode.Constraint(bundlePrefix: "com.jetbrains.")]
        #expect(ModeResolver.eligibleModes([ide], context: .init(bundleId: "com.jetbrains.intellij")).count == 1)
        #expect(ModeResolver.eligibleModes([ide], context: .init(bundleId: "com.jetbrains.pycharm")).count == 1)
        #expect(ModeResolver.eligibleModes([ide], context: .init(bundleId: "com.apple.dt.Xcode")).isEmpty)
    }

    @Test func bundlePrefixIsCaseInsensitive() {
        var ide = mode("ide")
        ide.constraints = [Mode.Constraint(bundlePrefix: "com.jetbrains.")]
        #expect(ModeResolver.eligibleModes([ide], context: .init(bundleId: "COM.JetBrains.GoLand")).count == 1)
    }

    @Test func windowTitleConstrains() {
        var review = mode("review")
        review.constraints = [Mode.Constraint(windowTitle: #"(?i)pull request"#)]
        #expect(ModeResolver.eligibleModes([review],
            context: .init(bundleId: "com.google.Chrome", windowTitle: "Add modes · Pull Request #42")).count == 1)
        #expect(ModeResolver.eligibleModes([review],
            context: .init(bundleId: "com.google.Chrome", windowTitle: "Inbox")).isEmpty)
        #expect(ModeResolver.eligibleModes([review],
            context: .init(bundleId: "com.google.Chrome", windowTitle: nil)).isEmpty)
    }

    @Test func bundleIdBeatsBundlePrefixOnSharedKey() {
        var exact = mode("exact", keys: ["right_option"])
        exact.constraints = [Mode.Constraint(bundleId: "com.jetbrains.intellij")]
        var prefix = mode("prefix", keys: ["right_option"])
        prefix.constraints = [Mode.Constraint(bundlePrefix: "com.jetbrains.")]
        let m = phaseA([prefix, exact],
            context: .init(bundleId: "com.jetbrains.intellij"), triggerKey: "right_option")
        #expect(m?.id == "exact")
    }

    @Test func urlBeatsWindowTitleOnSharedKey() {
        var titled = mode("titled", keys: ["right_option"])
        titled.constraints = [Mode.Constraint(windowTitle: #"(?i)github"#)]
        var urled = mode("urled", keys: ["right_option"])
        urled.constraints = [Mode.Constraint(urlPattern: #"github\.com"#)]
        let m = phaseA([titled, urled],
            context: .init(bundleId: "com.google.Chrome", url: "https://github.com/x", windowTitle: "GitHub"),
            triggerKey: "right_option")
        #expect(m?.id == "urled")
    }

    @Test func requiresWindowTitleContextOnlyWhenAModeUsesIt() {
        var titled = mode("titled")
        titled.constraints = [Mode.Constraint(windowTitle: #"x"#)]
        #expect(ModeResolver.requiresWindowTitleContext([titled]))
        #expect(!ModeResolver.requiresWindowTitleContext([mode("plain")]))
        var off = titled; off.enabled = false
        #expect(!ModeResolver.requiresWindowTitleContext([off]))
    }

    @Test func constraintFieldsCombineForSpecificity() {
        var both = mode("both", keys: ["right_option"])
        both.constraints = [Mode.Constraint(bundleId: "com.google.Chrome", urlPattern: #"github\.com"#)]
        var urlOnly = mode("urlOnly", keys: ["right_option"])
        urlOnly.constraints = [Mode.Constraint(urlPattern: #"github\.com"#)]
        let m = phaseA([urlOnly, both],
            context: .init(bundleId: "com.google.Chrome", url: "https://github.com/x"),
            triggerKey: "right_option")
        #expect(m?.id == "both")
    }

    @Test func triggerKeyBindingSelectsKeyedMode() {
        let plain = mode("plain")
        let email = mode("email", keys: ["right_option"])
        let m = phaseA([plain, email], context: .init(), triggerKey: "right_option")
        #expect(m?.id == "email")
    }

    @Test func everyTriggerKeyOnAModeSelectsIt() {
        let plain = mode("plain", keys: ["right_command"])
        let email = mode("email", keys: ["fn", "mouse4"])
        #expect(phaseA([plain, email], context: .init(), triggerKey: "mouse4")?.id == "email")
        #expect(phaseA([plain, email], context: .init(), triggerKey: "fn")?.id == "email")
    }

    @Test func contextDefaultPrefersAppSpecificMode() {
        let plain = mode("plain")
        let email = mode("email", bundles: ["com.apple.mail"])
        let m = phaseA([plain, email],
            context: .init(bundleId: "com.apple.mail"), triggerKey: nil)
        #expect(m?.id == "email")
    }

    @Test func fallsBackToDirectWhenNoKeyAndNoContextMatch() {
        let plain = mode("plain")
        let email = mode("email", bundles: ["com.apple.mail"])
        let m = phaseA([plain, email], context: .init(bundleId: "com.apple.notes"), triggerKey: nil)
        #expect(m?.id == Mode.directId)
    }

    @Test func keyPressFallsThroughToDirectWhenDirectOwnsTheKey() {
        let plain = mode("plain")
        let email = mode("email", keys: ["right_option"], bundles: ["com.apple.mail"])
        let m = phaseA([plain, email],
            context: .init(bundleId: "com.apple.notes"), triggerKey: "right_option",
            direct: directOwning("right_option"))
        #expect(m?.id == Mode.direct.id)
        #expect(m?.aiRewrite == nil)
    }

    @Test func keyPressDoesNotDictateWhenDirectDoesNotOwnTheKey() {
        let plain = mode("plain")
        let email = mode("email", keys: ["right_option"], bundles: ["com.apple.mail"])
        let m = phaseA([plain, email],
            context: .init(bundleId: "com.apple.notes"), triggerKey: "right_option",
            direct: directOwning("fn"))
        #expect(m == nil)
    }

    @Test func directOwnsTheKeyUnderAnAliasSpelling() {
        let chorded = mode("chorded", keys: ["hyper"], bundles: ["com.apple.mail"])
        let m = phaseA([chorded],
            context: .init(bundleId: "com.apple.notes"), triggerKey: "hyper",
            direct: directOwning("control+option+shift+command"))
        #expect(m?.id == Mode.direct.id)
    }

    @Test func keyPressRunsConstrainedModeInsideItsContext() {
        let plain = mode("plain")
        let email = mode("email", keys: ["right_option"], bundles: ["com.apple.mail"])
        let m = phaseA([plain, email],
            context: .init(bundleId: "com.apple.mail"), triggerKey: "right_option")
        #expect(m?.id == "email")
    }

    @Test func userNamedDirectCannotCollideWithTheSystemFloor() {
        // "_direct" lives in the reserved "_" namespace the slugger can never produce from user
        // input, so a user mode named "Direct" gets a distinct id and the two never clash.
        let userId = ModeStore.newID(for: "Direct", existing: [Mode.directId])
        #expect(userId == "direct")
        #expect(userId != Mode.directId)
        #expect(Mode.direct.isSystem)
        #expect(!mode("direct").isSystem)
    }

    @Test func onlyTheBuiltInIdsAreSystemModes() {
        #expect(Mode.voiceCommands.isSystem)
        #expect(!mode("_scratch").isSystem)
    }

    @Test func keyPressFallsThroughToDirectWhenAllBoundModesAreIneligible() {
        let slack = mode("slack", keys: ["right_option"], bundles: ["com.tinyspeck.slackmacgap"])
        let obsidian = mode("obsidian", keys: ["right_option"], bundles: ["md.obsidian"])
        let m = phaseA([slack, obsidian],
            context: .init(bundleId: "com.apple.notes"), triggerKey: "right_option",
            direct: directOwning("right_option"))
        #expect(m?.id == Mode.direct.id)
    }

    @Test func keyPressDoesNotDictateWhenEveryBoundModeIsIneligibleAndDirectIsElsewhere() {
        let slack = mode("slack", keys: ["right_option"], bundles: ["com.tinyspeck.slackmacgap"])
        let obsidian = mode("obsidian", keys: ["right_option"], bundles: ["md.obsidian"])
        let m = phaseA([slack, obsidian],
            context: .init(bundleId: "com.apple.notes"), triggerKey: "right_option",
            direct: directOwning("fn"))
        #expect(m == nil)
    }

    @Test func aKeylessStartStillFallsBackToDirect() {
        let email = mode("email", keys: ["right_option"], bundles: ["com.apple.mail"])
        let m = phaseA([email], context: .init(bundleId: "com.apple.notes"), triggerKey: nil,
            direct: directOwning("fn"))
        #expect(m?.id == Mode.directId)
    }

    @Test func sharedKeyRoutesByAppContext() {
        let slack = mode("slack", keys: ["right_option"], bundles: ["com.tinyspeck.slackmacgap"])
        let obsidian = mode("obsidian", keys: ["right_option"], bundles: ["md.obsidian"])
        let modes = [slack, obsidian]
        let inSlack = phaseA(modes,
            context: .init(bundleId: "com.tinyspeck.slackmacgap"), triggerKey: "right_option")
        let inObsidian = phaseA(modes,
            context: .init(bundleId: "md.obsidian"), triggerKey: "right_option")
        #expect(inSlack?.id == "slack")
        #expect(inObsidian?.id == "obsidian")
    }

    @Test func sharedKeyConstrainedBeatsUnconstrainedInItsApp() {
        let plain = mode("plain", keys: ["right_option"])
        let markdown = mode("markdown", keys: ["right_option"], bundles: ["md.obsidian"])
        let modes = [plain, markdown]
        let inObsidian = phaseA(modes,
            context: .init(bundleId: "md.obsidian"), triggerKey: "right_option")
        // An unconstrained mode sharing the key stays eligible everywhere, so the press outside
        // Obsidian runs it rather than falling through to Direct.
        let elsewhere = phaseA(modes,
            context: .init(bundleId: "com.apple.Notes"), triggerKey: "right_option")
        #expect(inObsidian?.id == "markdown")
        #expect(elsewhere?.id == "plain")
    }

    @Test func phaseAPrefersMostSpecificConstraintOverDeclarationOrder() {
        let app = mode("app", bundles: ["com.google.Chrome"])                                  // score 1
        let appUrl = mode("appurl", bundles: ["com.google.Chrome"], urlPattern: #"github\.com"#) // score 3
        let ctx = RoutingContext(bundleId: "com.google.Chrome", url: "https://github.com/x")
        let m = phaseA([app, appUrl], context: ctx, triggerKey: nil)
        #expect(m?.id == "appurl")
    }

    @Test func suffixPhraseRoutesAndStrips() {
        let email = mode("email", phrases: [#"(?i)\bas an email$"#])
        let r = ModeResolver.resolvePhaseB(eligibleModes: [email], transcript: "send this to bob as an email")
        #expect(r.routedModeId == "email")
        #expect(r.transcript == "send this to bob")
    }

    @Test func aRecordedRoutingPhraseIsStrippedTheSameWayLater() {
        let phrase = #"(?i)\bas an email$"#
        #expect(ModeResolver.strippingRoutingPhrase(phrase, from: "send this to bob as an email.") == "send this to bob")
        #expect(ModeResolver.strippingRoutingPhrase(phrase, from: "no phrase here") == "no phrase here")
    }

    @Test func aSpokenPhraseNeverRoutesIntoAAgentMode() {
        var agent = mode("agent", phrases: [#"(?i)\bto the agent$"#])
        agent.output = .agent
        let r = ModeResolver.resolvePhaseB(eligibleModes: [agent], transcript: "run the tests to the agent")
        #expect(r.routedModeId == nil)
        #expect(r.transcript == "run the tests to the agent")
    }

    @Test func noPhraseMatchLeavesTranscriptUnchanged() {
        let email = mode("email", phrases: [#"(?i)\bas an email$"#])
        let r = ModeResolver.resolvePhaseB(eligibleModes: [email], transcript: "just a normal sentence")
        #expect(r.routedModeId == nil)
        #expect(r.transcript == "just a normal sentence")
    }

    @Test func multiplePhrasesPerMode() {
        let pig = mode("pig", phrases: [#"(?i)\bas pig latin$"#, #"(?i)\bpig latinize$"#])
        #expect(ModeResolver.resolvePhaseB(eligibleModes: [pig], transcript: "hello world pig latinize").routedModeId == "pig")
        #expect(ModeResolver.resolvePhaseB(eligibleModes: [pig], transcript: "hello as pig latin").routedModeId == "pig")
    }

    @Test func suffixPhraseToleratesSTTPunctuationAndCase() {
        let email = mode("email", phrases: [#"(?i)\bas an email$"#])
        let r = ModeResolver.resolvePhaseB(eligibleModes: [email], transcript: "send this to bob as an email.")
        #expect(r.routedModeId == "email")
        #expect(r.transcript == "send this to bob")
    }

    @Test func phraseMustMatchAtSuffixNotMiddle() {
        let email = mode("email", phrases: [#"(?i)\bas an email$"#])
        let r = ModeResolver.resolvePhaseB(eligibleModes: [email], transcript: "as an email send this to bob")
        #expect(r.routedModeId == nil)
    }

    @Test func fallsBackToDirectWhenTheOnlyModeIsIneligible() {
        let plain = mode("plain", bundles: ["com.apple.mail"])
        let m = phaseA([plain], context: .init(bundleId: "com.apple.notes"), triggerKey: nil)
        #expect(m?.id == Mode.directId)
    }

    @Test func urlOnlyConstraintMatchesByURL() {
        var gh = mode("gh")
        gh.constraints = [Mode.Constraint(bundleId: nil, urlPattern: #"github\.com"#)]
        #expect(ModeResolver.eligibleModes([gh], context: .init(bundleId: "anything", url: "https://github.com/x")).count == 1)
        #expect(ModeResolver.eligibleModes([gh], context: .init(bundleId: "anything", url: "https://gitlab.com")).isEmpty)
    }

    @Test func phaseBPrefersMoreSpecificEligibleModeOverDeclarationOrder() {
        let search = #"(?i)\bas search$"#
        let b = mode("b", phrases: [search], bundles: ["md.obsidian"])         // ineligible in Chrome
        let c = mode("c", phrases: [search], bundles: ["com.google.Chrome"])   // specific, score 1
        let d = mode("d", phrases: [search])                                   // unconstrained, score 0
        let ctx = RoutingContext(bundleId: "com.google.Chrome")
        let eligible = ModeResolver.eligibleModes([d, b, c], context: ctx)
        let r = ModeResolver.resolvePhaseB(eligibleModes: eligible, transcript: "find this as search", context: ctx)
        #expect(r.routedModeId == "c")
        #expect(r.transcript == "find this")
    }

    @Test func requiresURLContextOnlyWhenAnEnabledModeHasURLPattern() {
        let plain = mode("plain")
        let appOnly = mode("app", bundles: ["com.apple.mail"])
        #expect(ModeResolver.requiresURLContext([plain, appOnly]) == false)

        let urlMode = mode("gmail", bundles: ["com.google.Chrome"], urlPattern: #"mail\.google\.com"#)
        #expect(ModeResolver.requiresURLContext([plain, urlMode]) == true)

        let disabledURLMode = mode("off", enabled: false, bundles: ["com.google.Chrome"], urlPattern: #"x"#)
        #expect(ModeResolver.requiresURLContext([plain, disabledURLMode]) == false)
    }

    @Test func invalidRoutingPatternsDoNotRequestContextProbes() {
        let unsafeURL = mode("unsafe-url", urlPattern: #"(a+)+$"#)
        var unsafeTitle = mode("unsafe-title")
        unsafeTitle.constraints = [.init(windowTitle: #"(a+)+$"#)]
        #expect(!ModeResolver.requiresURLContext([unsafeURL]))
        #expect(!ModeResolver.requiresWindowTitleContext([unsafeTitle]))
    }

    @Test func phaseBTiesBreakByDeclarationOrder() {
        let search = #"(?i)\bas search$"#
        let d1 = mode("d1", phrases: [search])
        let d2 = mode("d2", phrases: [search])   // equal specificity (both unconstrained)
        let r = ModeResolver.resolvePhaseB(eligibleModes: [d1, d2], transcript: "x as search")
        #expect(r.routedModeId == "d1")
    }

    @Test(arguments: [
        "summarize this thread as prompt",
        "summarize this thread as prompt.",       // Parakeet/Whisper default
        "summarize this thread as prompt!",
        "summarize this thread as prompt?",
        "summarize this thread as prompt...",
        "summarize this thread as prompt. ",
        "summarize this thread as prompt ",
        "summarize this thread as prompt,\n",
        "summarize this thread As Prompt.",
        "summarize this thread AS PROMPT",
    ])
    func bareLiteralPhraseToleratesCommonSTTEndings(_ transcript: String) {
        let ai = mode("ai-prompt", phrases: ["as prompt"])
        let r = ModeResolver.resolvePhaseB(eligibleModes: [ai], transcript: transcript)
        #expect(r.routedModeId == "ai-prompt")
        #expect(r.transcript == "summarize this thread")
    }

    @Test(arguments: ["summarize this thread as a prompt.", "summarize this thread as prompt", "Summarize this thread, as a prompt"])
    func theSeededPromptModeTakesBothSuffixes(_ transcript: String) throws {
        let seeded = try #require(ModeStore.starterModes().first { $0.id == "ai-prompt" })
        var ai = mode("ai-prompt", phrases: seeded.triggerPhrases)
        ai.enabled = true
        let r = ModeResolver.resolvePhaseB(eligibleModes: [ai], transcript: transcript)
        #expect(r.routedModeId == "ai-prompt")
        #expect(r.transcript.lowercased().hasPrefix("summarize this thread"))
        #expect(!r.transcript.lowercased().contains("prompt"))
    }

    @Test func bareLiteralPhraseHonorsLeadingWordBoundary() {
        let ai = mode("ai-prompt", phrases: ["as prompt"])
        #expect(ModeResolver.resolvePhaseB(eligibleModes: [ai], transcript: "this has prompt").routedModeId == nil)
        #expect(ModeResolver.resolvePhaseB(eligibleModes: [ai], transcript: "increase the gas prompt").routedModeId == nil)
        let r = ModeResolver.resolvePhaseB(eligibleModes: [ai], transcript: "rewrite this as prompt")
        #expect(r.routedModeId == "ai-prompt")
        #expect(r.transcript == "rewrite this")
    }

    @Test func bareLiteralPhraseMustBeAtEndNotMiddle() {
        let ai = mode("ai-prompt", phrases: ["as prompt"])
        #expect(ModeResolver.resolvePhaseB(eligibleModes: [ai], transcript: "as prompt summarize this").routedModeId == nil)
    }

    @Test func regexPhraseStillSupported() {
        let note = mode("note", phrases: [#"(?i)\bas (a |an )?note$"#])
        #expect(ModeResolver.resolvePhaseB(eligibleModes: [note], transcript: "jot this as a note.").transcript == "jot this")
        #expect(ModeResolver.resolvePhaseB(eligibleModes: [note], transcript: "jot this as note").transcript == "jot this")
        #expect(ModeResolver.resolvePhaseB(eligibleModes: [note], transcript: "jot this down").routedModeId == nil)
    }

    @Test func caseSensitivityCanBeOptedBackIn() {
        let m = mode("cs", phrases: [#"(?-i)as prompt"#])
        #expect(ModeResolver.resolvePhaseB(eligibleModes: [m], transcript: "do this as prompt").routedModeId == "cs")
        #expect(ModeResolver.resolvePhaseB(eligibleModes: [m], transcript: "do this As Prompt").routedModeId == nil)
    }


    @Test func theKeyTraceSaysWhyEachModeOnThePressedKeyLost() {
        let slack = mode("slack", keys: ["right_option"])
        let ide = mode("ide", keys: ["right_option"], bundles: ["com.microsoft.VSCode"])
        let mail = mode("mail", keys: ["right_option"], bundles: ["com.apple.mail"])
        let notes = mode("notes", keys: ["right_option"])
        let other = mode("other", keys: ["fn"])
        let trace = ModeResolver.keyCandidates(
            modes: [slack, ide, mail, notes, other], context: .init(bundleId: "com.microsoft.VSCode"),
            triggerKey: "right_option")
        #expect(trace.map(\.id) == ["slack", "ide", "mail", "notes"])
        #expect(trace.map(\.verdict) == [.lessSpecific, .chosen, .notAvailableHere, .lessSpecific])
    }

    @Test func anEquallySpecificModeLosesToTheOneListedFirst() {
        let slack = mode("slack", keys: ["right_option"])
        let notes = mode("notes", keys: ["right_option"])
        let trace = ModeResolver.keyCandidates(modes: [slack, notes], context: .init(), triggerKey: "right_option")
        #expect(trace.map(\.verdict) == [.chosen, .laterInList])
    }

    @Test func aKeyOwnedByOneModeThatWonLeavesNoTrace() {
        let slack = mode("slack", keys: ["right_option"])
        #expect(ModeResolver.keyCandidates(modes: [slack], context: .init(), triggerKey: "right_option").isEmpty)
        #expect(ModeResolver.keyCandidates(modes: [slack], context: .init(), triggerKey: nil).isEmpty)
    }

    @Test func aLoneModeThatCannotRunHereIsStillTraced() {
        let mail = mode("mail", keys: ["fn"], bundles: ["com.apple.mail"])
        let trace = ModeResolver.keyCandidates(modes: [mail], context: .init(bundleId: "com.apple.notes"), triggerKey: "fn")
        #expect(trace.map(\.verdict) == [.notAvailableHere])
    }

    @Test func aDisabledModeIsLeftOutOfTheTrace() {
        let slack = mode("slack", keys: ["right_option"])
        let off = mode("off", enabled: false, keys: ["right_option"])
        #expect(ModeResolver.keyCandidates(modes: [slack, off], context: .init(), triggerKey: "right_option").isEmpty)
    }

    @Test func phaseAReasonIsTriggerKeyForAKeySelectedMode() {
        let polish = mode("polish", keys: ["right_option"])
        let r = ModeResolver.resolvePhaseAWithReason(
            modes: [polish], directFallback: .direct, context: .init(), triggerKey: "right_option")
        #expect(r?.mode.id == "polish")
        #expect(r?.reason == .triggerKey)
    }

    @Test func phaseAReasonIsContextRuleForAConstraintWonMode() {
        let mail = mode("mail", bundles: ["com.apple.mail"])
        let r = ModeResolver.resolvePhaseAWithReason(
            modes: [mail], directFallback: .direct, context: .init(bundleId: "com.apple.mail"), triggerKey: nil)
        #expect(r?.mode.id == "mail")
        #expect(r?.reason == .contextRule)
    }

    @Test func phaseAReasonIsFallbackWhenNothingMatches() {
        let mail = mode("mail", bundles: ["com.apple.mail"])
        let r = ModeResolver.resolvePhaseAWithReason(
            modes: [mail], directFallback: .direct, context: .init(bundleId: "com.apple.notes"), triggerKey: nil)
        #expect(r?.mode.id == Mode.directId)
        #expect(r?.reason == .fallback)
    }

    @Test func phaseAReasonIsFallbackWhenBoundKeyIsIneligibleHereAndDirectOwnsIt() {
        let mail = mode("mail", keys: ["fn"], bundles: ["com.apple.mail"])
        let r = ModeResolver.resolvePhaseAWithReason(
            modes: [mail], directFallback: directOwning("fn"),
            context: .init(bundleId: "com.apple.notes"), triggerKey: "fn")
        #expect(r?.mode.id == Mode.directId)
        #expect(r?.reason == .fallback)
    }

    @Test func phaseAHasNoResultWhenBoundKeyIsIneligibleHereAndDirectIsElsewhere() {
        let mail = mode("mail", keys: ["fn"], bundles: ["com.apple.mail"])
        let r = ModeResolver.resolvePhaseAWithReason(
            modes: [mail], directFallback: directOwning("right_option"),
            context: .init(bundleId: "com.apple.notes"), triggerKey: "fn")
        #expect(r == nil)
    }

    @Test func phaseBReportsTheMatchedPhrase() {
        let email = mode("email", phrases: ["as an email"])
        let r = ModeResolver.resolvePhaseB(eligibleModes: [email], transcript: "send this to bob as an email")
        #expect(r.routedModeId == "email")
        #expect(r.matchedPhrase == "as an email")
    }

    @Test func aSharedKeyStartsTheModeWithoutAPhraseAndThePhraseReachesTheOther() {
        let draft = mode("slack-draft", keys: ["f13"], phrases: ["as draft"], bundles: ["com.tinyspeck.slackmacgap"])
        let slack = mode("slack", keys: ["f13"], bundles: ["com.tinyspeck.slackmacgap"])
        let context = RoutingContext(bundleId: "com.tinyspeck.slackmacgap")
        let modes = [draft, slack]
        let pressed = ModeResolver.resolvePhaseAWithReason(
            modes: modes, directFallback: .direct, context: context, triggerKey: "f13")
        #expect(pressed?.mode.id == "slack")
        #expect(pressed?.reason == .triggerKey)

        let eligible = ModeResolver.eligibleModes(modes, context: context)
        let plain = TakeRouting.phaseB(raw: "hello", eligible: eligible, context: context, pressMode: pressed?.mode)
        #expect(plain.mode?.id == "slack")
        #expect(!plain.routedByPhrase)
        let routed = TakeRouting.phaseB(
            raw: "hello as draft", eligible: eligible, context: context, pressMode: pressed?.mode)
        #expect(routed.mode?.id == "slack-draft")
        #expect(routed.result.transcript == "hello")
    }

    @Test func aModeWithAPhraseNeverTakesTheKeyFromAModeWithoutOneWhateverItsAppRule() {
        let draft = mode("slack-draft", keys: ["f13"], phrases: ["as draft"], bundles: ["com.tinyspeck.slackmacgap"])
        let general = mode("general", keys: ["f13"])
        let slack = RoutingContext(bundleId: "com.tinyspeck.slackmacgap")
        #expect(phaseA([draft, general], context: slack, triggerKey: "f13")?.id == "general")
        let eligible = ModeResolver.eligibleModes([draft, general], context: slack)
        let routed = TakeRouting.phaseB(raw: "hello as draft", eligible: eligible, context: slack, pressMode: general)
        #expect(routed.mode?.id == "slack-draft")

        let elsewhere = mode("elsewhere", keys: ["f13"], bundles: ["com.apple.mail"])
        #expect(phaseA([draft, elsewhere], context: slack, triggerKey: "f13")?.id == "slack-draft")
    }

    @Test func aNarrowerAppRuleStillWinsTheKeyAmongModesWithoutAPhrase() {
        let general = mode("general", keys: ["f13"])
        let slack = mode("slack", keys: ["f13"], bundles: ["com.tinyspeck.slackmacgap"])
        #expect(phaseA([general, slack], context: .init(bundleId: "com.tinyspeck.slackmacgap"), triggerKey: "f13")?.id
            == "slack")
    }

    @Test func aScopedSpokenVariantLeavesTheAgentModesKeyToTheAgentMode() {
        var agent = Mode.agentMode
        agent.triggerKeys = [.init(key: "f13")]
        var draft = mode("as-draft", keys: ["f13"], phrases: ["as draft"], bundles: ["com.mitchellh.ghostty"])
        draft.output = .cursor
        let terminal = RoutingContext(bundleId: "com.mitchellh.ghostty")
        let modes = [draft, agent]
        let pressed = ModeResolver.resolvePhaseAWithReason(
            modes: modes, directFallback: .direct, context: terminal, triggerKey: "f13")
        #expect(pressed?.mode.id == Mode.agentModeId)

        let eligible = ModeResolver.eligibleModes(modes, context: terminal)
        let routed = TakeRouting.phaseB(
            raw: "fix the build as draft", eligible: eligible, context: terminal, pressMode: pressed?.mode)
        #expect(routed.mode?.id == "as-draft")
        #expect(routed.result.transcript == "fix the build")

        #expect(ModeResolver.keyCandidates(modes: modes, context: terminal, triggerKey: "f13").map(\.verdict)
            == [.waitsForPhrase, .chosen])
    }

    @Test func whenBothOrNeitherHaveAPhraseTheFirstListedWinsTheKey() {
        let a = mode("a", keys: ["f13"], phrases: ["as a"])
        let b = mode("b", keys: ["f13"], phrases: ["as b"])
        #expect(phaseA([a, b], context: .init(), triggerKey: "f13")?.id == "a")
        let c = mode("c", keys: ["f13"])
        let d = mode("d", keys: ["f13"])
        #expect(phaseA([c, d], context: .init(), triggerKey: "f13")?.id == "c")
    }

    @Test func aPhraseThatMatchesWithoutAnyWordsDoesNotCostItsModeTheKey() {
        for phrase in ["$^", "(as draft)?", "x*", "^"] {
            let broken = mode("broken", keys: ["f13"], phrases: [phrase])
            let plain = mode("plain", keys: ["f13"])
            #expect(phaseA([broken, plain], context: .init(), triggerKey: "f13")?.id == "broken", "\(phrase)")
            #expect(TriggerKeyConflicts.conflict(for: plain, in: [broken, plain])?.kind == .collision, "\(phrase)")
            #expect(ModeResolver.keyCandidates(modes: [broken, plain], context: .init(), triggerKey: "f13").map(\.verdict)
                == [.chosen, .laterInList], "\(phrase)")
        }
        let mixed = mode("draft", keys: ["f13"], phrases: ["$^", "as draft"])
        #expect(phaseA([mixed, mode("plain", keys: ["f13"])], context: .init(), triggerKey: "f13")?.id == "plain")
    }

    @Test func anAnchoredPhraseWithAnEmptyBranchStillRoutesWhenItsWordsAreSaid() {
        let draft = mode("draft", keys: ["f13"], phrases: ["^|as draft"])
        let routed = TakeRouting.phaseB(
            raw: "hello as draft", eligible: [draft], context: .init(), pressMode: mode("plain", keys: ["f13"]))
        #expect(routed.mode?.id == "draft")
        #expect(routed.result.transcript == "hello")
    }

    @Test func anAgentModesPhrasesDoNotMakeItYieldTheKey() {
        var agent = mode("agent", keys: ["f13"], phrases: ["to the agent"])
        agent.output = .agent
        let notes = mode("notes", keys: ["f13"])
        #expect(phaseA([agent, notes], context: .init(), triggerKey: "f13")?.id == "agent")
    }

    @Test func theKeyTraceSaysAModeLostBecauseItWaitsForItsPhrase() {
        let draft = mode("slack-draft", keys: ["f13"], phrases: ["as draft"])
        let slack = mode("slack", keys: ["f13"])
        let trace = ModeResolver.keyCandidates(modes: [draft, slack], context: .init(), triggerKey: "f13")
        #expect(trace.map(\.id) == ["slack-draft", "slack"])
        #expect(trace.map(\.verdict) == [.waitsForPhrase, .chosen])
    }

    @Test func theKeyTraceNamesThePhraseWheneverAModeWithoutOneTookTheKey() {
        let slack = mode("slack", keys: ["f13"])
        let draft = mode("slack-draft", keys: ["f13"], phrases: ["as draft"])
        #expect(ModeResolver.keyCandidates(modes: [slack, draft], context: .init(), triggerKey: "f13")
            .map(\.verdict) == [.chosen, .waitsForPhrase])

        let a = mode("a", keys: ["f13"], phrases: ["as a"])
        let b = mode("b", keys: ["f13"], phrases: ["as b"])
        #expect(ModeResolver.keyCandidates(modes: [a, b], context: .init(), triggerKey: "f13")
            .map(\.verdict) == [.chosen, .laterInList])

        let loose = mode("loose", keys: ["f13"], phrases: ["as loose"])
        let scoped = mode("scoped", keys: ["f13"], bundles: ["com.tinyspeck.slackmacgap"])
        #expect(ModeResolver.keyCandidates(
            modes: [loose, scoped], context: .init(bundleId: "com.tinyspeck.slackmacgap"), triggerKey: "f13")
            .map(\.verdict) == [.waitsForPhrase, .chosen])

        let general = mode("general", keys: ["f13"])
        let slackOnly = mode("slack-only", keys: ["f13"], bundles: ["com.tinyspeck.slackmacgap"])
        #expect(ModeResolver.keyCandidates(
            modes: [general, slackOnly], context: .init(bundleId: "com.tinyspeck.slackmacgap"), triggerKey: "f13")
            .map(\.verdict) == [.lessSpecific, .chosen])
    }

    @Test func aPhraseThatCanNeverRouteDoesNotMakeAModeYieldTheKey() {
        let broken = mode("broken", keys: ["f13"], phrases: ["["])
        let blank = mode("blank", keys: ["f13"], phrases: ["  ", "\n"])
        let slack = mode("slack", keys: ["f13"])
        #expect(phaseA([broken, slack], context: .init(), triggerKey: "f13")?.id == "broken")
        #expect(phaseA([blank, slack], context: .init(), triggerKey: "f13")?.id == "blank")
        let mixed = mode("mixed", keys: ["f13"], phrases: ["[", "as mixed"])
        #expect(phaseA([mixed, slack], context: .init(), triggerKey: "f13")?.id == "slack")
    }

    @Test func contextAutoStartStillTakesTheFirstListedModeWithAPhrase() {
        let draft = mode("slack-draft", phrases: ["as draft"], bundles: ["com.tinyspeck.slackmacgap"])
        let slack = mode("slack", bundles: ["com.tinyspeck.slackmacgap"])
        #expect(phaseA([draft, slack], context: .init(bundleId: "com.tinyspeck.slackmacgap"), triggerKey: nil)?.id
            == "slack-draft")
    }
}

// A mode's trigger is registered globally unless its constraints prove it cannot run in the frontmost
// app. Only the bundle fields can prove that at registration time — URL and window title are unknowable
// without probing, so a constraint carrying only those keeps the key claimed.
struct ModeClaimTests {
    private func constrained(_ constraints: [Mode.Constraint]) -> Mode {
        var m = try! ModeStore.decode(from: "schema_version = 1\nname = \"m\"", id: "m")
        m.triggerKeys = [Mode.TriggerKey(key: "fn")]
        m.constraints = constraints
        return m
    }

    @Test func unconstrainedModeClaimsEverywhere() {
        #expect(ModeResolver.canClaimKey(constrained([]), bundleId: "com.apple.Notes"))
    }

    @Test func aBundleScopedModeReleasesItsKeyElsewhere() {
        let m = constrained([.init(bundleId: "com.vmware.fusion")])
        #expect(ModeResolver.canClaimKey(m, bundleId: "com.vmware.fusion"))
        #expect(!ModeResolver.canClaimKey(m, bundleId: "com.apple.Notes"))
    }

    @Test func aURLScopedModeKeepsClaimingWhereTheURLIsUnknown() {
        let m = constrained([.init(urlPattern: "mail\\.google\\.com")])
        #expect(ModeResolver.canClaimKey(m, bundleId: "com.apple.Notes"))
    }

    @Test func aWindowTitleScopedModeKeepsClaiming() {
        let m = constrained([.init(windowTitle: "(?i)pull request")])
        #expect(ModeResolver.canClaimKey(m, bundleId: "com.apple.Notes"))
    }

    @Test func bundlePrefixMatchesCaseInsensitively() {
        let m = constrained([.init(bundlePrefix: "com.google.")])
        #expect(ModeResolver.canClaimKey(m, bundleId: "COM.GOOGLE.Chrome"))
        #expect(!ModeResolver.canClaimKey(m, bundleId: "com.apple.Safari"))
    }

    @Test func oneUnprovableConstraintKeepsTheKeyClaimed() {
        let m = constrained([.init(bundleId: "com.vmware.fusion"), .init(urlPattern: "example\\.com")])
        #expect(ModeResolver.canClaimKey(m, bundleId: "com.apple.Notes"))
    }

    @Test func aBundleMismatchDisprovesAConstraintCarryingAURL() {
        let m = constrained([.init(bundleId: "com.google.Chrome", urlPattern: "mail\\.google\\.com")])
        #expect(!ModeResolver.canClaimKey(m, bundleId: "com.apple.Notes"))
        #expect(ModeResolver.canClaimKey(m, bundleId: "com.google.Chrome"))
    }

    @Test func anUnknownFrontmostAppClaimsEverything() {
        #expect(ModeResolver.canClaimKey(constrained([.init(bundleId: "com.vmware.fusion")]), bundleId: nil))
    }
}

@Test func aStopOnlyShortcutNeverChoosesTheModeThatStarts() {
    let general = mode("general", keys: ["option+command+k"])
    var textEdit = mode("textedit", bundles: ["com.apple.TextEdit"])
    textEdit.triggerKeys = [Mode.TriggerKey(key: "option+command+k", pressStyle: "stop")]
    let ctx = RoutingContext(bundleId: "com.apple.TextEdit")
    #expect(phaseA([general, textEdit], context: ctx, triggerKey: "option+command+k")?.id == "general")
    #expect(ModeResolver.keyCandidates(modes: [general, textEdit], context: ctx, triggerKey: "option+command+k").isEmpty)
}
