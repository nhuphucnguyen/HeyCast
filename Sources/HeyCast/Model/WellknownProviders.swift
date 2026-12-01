import Foundation

/// One model inside a WellknownProvider preset.
struct WellknownModel {
    let id: String
    let supportsVision: Bool            // accepts image input on the preset endpoint
    let supportsReasoningEffort: Bool   // honors reasoning_effort low/high/max
}

/// A curated Assistant provider preset: fills baseURL and the model list so
/// the agent form only asks for an API key. The manual ("custom") path stays
/// available for anything not listed here. Wellknown agents always use the
/// OpenAI-compatible chat endpoint (callOpenAI), which both Z.AI's Coding
/// Plan and OpenCode Go expose with bearer auth.
struct WellknownProvider {
    let id: String
    let displayName: String
    let type: String              // AgentConfig.type the preset drives (always "openai" today)
    let baseURL: String           // includes the version path; callOpenAI appends /chat/completions
    let keyPlaceholder: String
    let note: String              // one-line hint shown under the provider picker
    let models: [WellknownModel]
}

enum WellknownProviders {
    /// Z.AI GLM Coding Plan. Plan keys are a separate key type from regular
    /// Z.AI API keys (created under Personal Coding Plan → Plan Overview);
    /// the coding endpoint is https://api.z.ai/api/coding/paas/v4 with
    /// standard bearer auth. glm-5.4 / glm-5.3-flash are natively multimodal
    /// on this endpoint, so no separate vision model/URL is needed. Z.AI
    /// normalizes reasoning_effort into three levels — low/high/max pass
    /// through 1:1 (nothing sent = max).
    static let zaiCodingPlan = WellknownProvider(
        id: "zai-coding-plan",
        displayName: "Z.AI Coding Plan",
        type: "openai",
        baseURL: "https://api.z.ai/api/coding/paas/v4",
        keyPlaceholder: "Coding Plan key (z.ai → Personal Coding Plan)",
        note: "GLM Coding Plan subscription key — a separate key type from regular Z.AI API keys. Both models read screenshots directly; reasoning effort maps to low / high / max (provider default = max).",
        models: [
            WellknownModel(id: "glm-5.4", supportsVision: true, supportsReasoningEffort: true),
            WellknownModel(id: "glm-5.3-flash", supportsVision: true, supportsReasoningEffort: true),
        ])

    /// OpenCode Go (opencode.ai/console → Go). Keys look like oc_sk_….
    /// OpenAI-compatible chat completions live under
    /// https://opencode.ai/inference/go/openai/v1. Vision support varies by
    /// model; reasoning_effort is passed through and normalized by the
    /// endpoint, so it stays optional per model.
    static let opencodeGo = WellknownProvider(
        id: "opencode-go",
        displayName: "OpenCode Go",
        type: "openai",
        baseURL: "https://opencode.ai/inference/go/openai/v1",
        keyPlaceholder: "oc_sk_… (opencode.ai/console)",
        note: "OpenCode Go / Go Plus subscription key from the OpenCode Console. Models marked vision read screenshots directly; reasoning effort is passed through where supported.",
        models: [
            WellknownModel(id: "glm-5.3-flash", supportsVision: true, supportsReasoningEffort: true),
            WellknownModel(id: "deepseek-v4.1-flash", supportsVision: true, supportsReasoningEffort: true),
            WellknownModel(id: "kimi-k3.1-pro", supportsVision: true, supportsReasoningEffort: true),
            WellknownModel(id: "grok-4.7", supportsVision: true, supportsReasoningEffort: true),
            WellknownModel(id: "gpt-6-luna", supportsVision: true, supportsReasoningEffort: true),
            WellknownModel(id: "claude-haiku-5-5", supportsVision: true, supportsReasoningEffort: true),
            WellknownModel(id: "gemini-4-argon", supportsVision: true, supportsReasoningEffort: true),
            WellknownModel(id: "hy4-flash-free", supportsVision: true, supportsReasoningEffort: false),
            WellknownModel(id: "longcat-2.5-free", supportsVision: true, supportsReasoningEffort: false),
        ])

    static let all: [WellknownProvider] = [zaiCodingPlan, opencodeGo]

    static func provider(id: String?) -> WellknownProvider? {
        guard let id else { return nil }
        return all.first { $0.id == id }
    }
}
