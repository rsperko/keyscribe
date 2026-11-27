import Testing
@testable import KeyScribeKit

struct TextTargetTests {
    @Test(arguments: [
        ("AXWebArea", false, false, true), ("AXWebArea", false, true, false), ("AXWebArea", true, false, false),
        ("AXWebArea", nil, false, false), ("AXWebArea", false, nil, false), ("AXWindow", false, false, false),
        ("AXApplication", false, false, false), ("AXGroup", false, false, false), ("AXTextArea", false, false, false),
        (nil, false, false, false),
    ] as [(String?, Bool?, Bool?, Bool)])
    func onlyAPagePlainlyAnsweredAsTakingNoTextSaysSo(role: String?, settable: Bool?, editableAncestor: Bool?, expected: Bool) {
        #expect(TextTarget.plainlyTakesNoText(role: role, valueSettable: settable, editableAncestor: editableAncestor) == expected)
    }

    @Test(arguments: [(false, false, false), (true, false, false), (false, true, false), (true, true, true)])
    func pastingIsHeldOnlyWhenThePressAndThePasteBothReadNoTextPlace(captured: Bool, current: Bool, held: Bool) {
        #expect(TextTarget.pastesNothingInto(
            captured: TargetSnapshot(bundleId: "a", takesNoText: captured), current: TargetSnapshot(bundleId: "a", takesNoText: current)) == held)
    }

    @Test func theTargetDecisionNeverLooksAtWhetherAPlaceTakesText() {
        let captured = TargetSnapshot(bundleId: "a", pid: 1, focusedWindowId: "w", takesNoText: true)
        #expect(decideInsertion(captured: captured, current: captured) == .insert)
    }
}
