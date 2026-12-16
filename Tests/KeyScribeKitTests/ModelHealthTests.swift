import Testing
@testable import KeyScribeKit

struct ModelHealthTests {
    private static let cohere = "cohere-transcribe-2"

    @Test(arguments: [
        (true, nil as Int?, true),
        (true, 1, true),
        (true, 2, false),
        (false, 1, false),
    ])
    func onlyFailuresFromDifferentRoutesAreRetested(failed: Bool, route: Int?, expected: Bool) {
        let id = Self.cohere
        let unknown = "not-in-catalog"
        var routes = [unknown: 9]
        routes[id] = route
        let result = ModelHealth.idsToRetest(
            failed: failed ? [id, unknown, "parakeet"] : [unknown, "parakeet"],
            recordedRoutes: routes, catalog: SpeechModelCatalog.all)
        #expect(result == (expected ? [id] : []))
    }
}
