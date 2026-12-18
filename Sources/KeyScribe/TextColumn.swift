struct TextColumn {
    let width: Int

    init(_ values: [String], minWidth: Int = 0) {
        width = max(minWidth, values.map(\.count).max() ?? 0)
    }

    func pad(_ value: String) -> String {
        value.padding(toLength: max(width, value.count), withPad: " ", startingAt: 0)
    }
}
