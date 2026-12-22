import Foundation
@testable import KeyScribeApp

@MainActor
func testHUD(
    defaults: UserDefaults = ScratchDefaults.make(), escape: any ChordRegistering = FakeChordRegistrar(),
    displays: HUDDisplays = .offscreen
) -> HUDController {
    HUDController(defaults: defaults, escape: escape, displays: displays)
}

@MainActor
func testSpeakingHUD(
    escape: any ChordRegistering = FakeChordRegistrar(), defaults: UserDefaults = ScratchDefaults.make(),
    displays: HUDDisplays = .offscreen
) -> SpeakingHUDController {
    SpeakingHUDController(escape: escape, defaults: defaults, displays: displays)
}
