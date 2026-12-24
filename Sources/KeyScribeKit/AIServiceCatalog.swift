import Foundation

// The single source of truth for the AI-service lineup (endpoints, default models, key-console links,
// sign-in methods, onboarding default). A rebranded downstream build swaps only this file plus its
// test-side mirror (AIServiceCatalogTests) — everything else derives from the catalog untouched.
//
// Swap contract: `all`, `defaultPreset`, `custom`, `permits`, `connectionFailureAdvice`, and
// `offeredModelID` must stay defined; `defaultPreset` must be a member of `all`; `custom` must remain
// defined even if a lineup omits it from the picker — `matching` and the managed-preset demotion fall
// back to it. Several presets may share one base URL when they differ in sign-in; `matching` tells them
// apart by the connection's auth method.
//
// `permits` decides which connections the build will talk to at all. It answers `true` here, so the public
// build restricts nothing; a lineup that exists to pin one endpoint narrows it (e.g. the base URL must
// normalize to the proxy's), which makes a hand-edited connections.toml naming another provider inert
// rather than merely absent from the picker. Only the app's composition roots read it, plus RewriteService's
// deprecated client-only initializer, which applies it rather than allowing everything. Every place that
// represents the build to the user or reaches the network (status badges, Test/Find models, the rewrite and
// preconnect paths, the connect sequence) takes it as a required argument with no default, so a new call
// site cannot silently permit everything and the test suite passes its own policy instead of inheriting a
// downstream's. The bare `Connection.configIssue` stays permissive, so narrowing the lineup never changes
// what "are these fields valid?" means.
//
// `connectionFailureAdvice` returns whole sentences when nothing answered at the full request URL,
// not the preset's base URL. The advice comes from the build's lineup, never from endpoint text: it is
// shown in Settings, first run, and the HUD and written to History and the public log, so it must hold
// no secret or user content.
//
// `offeredModelID` is asked for each entry of an OpenAI-style model list and returns the ID the
// endpoint routes. Two entries that map to the same ID are offered once; the first wins.
//
// Unlike `permits`, `connectionFailureAdvice` is a defaulted property on `ProviderTransport`,
// `HTTPLLMClient`, and `HTTPModelLister`; `offeredModelID` is a defaulted property on `HTTPModelLister`.
// Omitting one at a call site gives the build's own lineup rather than permitting anything. Tests about
// these paths pass their own.
//
// AIServiceCatalogContractTests must stay green under any lineup, and scripts/check-catalog-contract.sh runs
// the whole suite against a restrictive stand-in to prove no other test leans on the public one.
public enum AIServiceCatalog {
    public static let openAI = ConnectionPreset(
        id: "openai", name: "OpenAI", provider: .openai,
        defaultModel: "gpt-5.6-luna",
        keysURL: URL(string: "https://platform.openai.com/api-keys"))

    public static let anthropic = ConnectionPreset(
        id: "anthropic", name: "Anthropic", provider: .anthropic,
        defaultModel: "claude-haiku-4-5",
        keysURL: URL(string: "https://console.anthropic.com/settings/keys"))

    public static let gemini = ConnectionPreset(
        id: "gemini", name: "Gemini", provider: .gemini,
        defaultModel: "gemini-flash-lite-latest",
        keysURL: URL(string: "https://aistudio.google.com/apikey"))

    public static let openRouter = ConnectionPreset(
        id: "openrouter", name: "OpenRouter", provider: .openaiCompatible,
        baseURL: "https://openrouter.ai/api/v1", defaultModel: "google/gemini-3.1-flash-lite",
        keysURL: URL(string: "https://openrouter.ai/keys"))

    public static let groq = ConnectionPreset(
        id: "groq", name: "Groq", provider: .openaiCompatible,
        baseURL: "https://api.groq.com/openai/v1", defaultModel: "openai/gpt-oss-20b",
        keysURL: URL(string: "https://console.groq.com/keys"))

    public static let mistral = ConnectionPreset(
        id: "mistral", name: "Mistral", provider: .openaiCompatible,
        baseURL: "https://api.mistral.ai/v1", defaultModel: "mistral-small-latest",
        keysURL: URL(string: "https://console.mistral.ai/api-keys"))

    public static let custom = ConnectionPreset(
        id: "custom", name: "Custom AI", provider: .openaiCompatible,
        baseURL: nil, defaultModel: "", keysURL: nil,
        allowedAuthMethods: [.none, .apiKey, .tokenCommand],
        pickerLabelOverride: "Custom (OpenAI-compatible)")

    public static let all: [ConnectionPreset] = [openAI, anthropic, gemini, openRouter, groq, mistral, custom]

    public static let defaultPreset = openAI

    public static func permits(_ connection: Connection) -> Bool { true }

    public static func connectionFailureAdvice(for url: URL) -> String? { nil }

    public static func offeredModelID(listed id: String, in entry: [String: Any]) -> String { id }
}
