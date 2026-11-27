import Testing
@testable import KeyScribeApp

@MainActor
struct InstalledAppsIconTests {
    @Test func anIconNotLookedUpYetIsWarmedForLaterAndNotLookedUpInline() async {
        let bundle = "com.apple.calculator"
        #expect(InstalledApps.withKnownIcon(bundle) == nil)
        for _ in 0..<20 where InstalledApps.withKnownIcon(bundle) == nil { await Task.yield() }
        #expect(InstalledApps.withKnownIcon(bundle) == bundle)
        #expect(InstalledApps.withKnownIcon("com.example.not-installed") == nil)
    }
}
