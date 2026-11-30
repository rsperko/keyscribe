import Testing
@testable import KeyScribeApp

@MainActor
struct InstalledAppsIconTests {
    @Test func anIconNotLookedUpYetIsWarmedForLaterAndNotLookedUpInline() async {
        let bundle = "com.apple.calculator"
        #expect(InstalledApps.withKnownIcon(bundle) == nil)
        await waitFor { InstalledApps.withKnownIcon(bundle) != nil }
        #expect(InstalledApps.withKnownIcon(bundle) == bundle)
        #expect(InstalledApps.withKnownIcon("com.example.not-installed") == nil)
    }
}
