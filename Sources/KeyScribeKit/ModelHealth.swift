public enum ModelHealth {
    public static func idsToRetest(
        failed: Set<String>, recordedRoutes: [String: Int], catalog: [SpeechModelInfo]
    ) -> [String] {
        catalog.compactMap { model in
            guard failed.contains(model.id), (recordedRoutes[model.id] ?? 1) != model.computeRoute else { return nil }
            return model.id
        }
    }
}
