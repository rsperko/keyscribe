import AppKit
import KeyScribeKit

@MainActor
enum AgentMarkArtwork {
    private static var images: [String: NSImage] = [:]

    static func image(_ artwork: String) -> NSImage? {
        if let image = images[artwork] { return image }
        for location in ConnectorResources.bundleLocations() {
            guard let bundle = Bundle(url: location),
                  let url = bundle.url(forResource: artwork, withExtension: "pdf", subdirectory: "AgentMarks"),
                  let image = NSImage(contentsOf: url) else { continue }
            images[artwork] = image
            return image
        }
        return nil
    }
}
