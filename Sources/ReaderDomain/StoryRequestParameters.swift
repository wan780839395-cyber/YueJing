import CoreFoundation
import Foundation

extension StoryPresetVersion {
    /// Tavern's chat presets store an unset seed and a disabled top-k.
    /// Forwarding either sentinel can turn an absent option into a literal
    /// provider value. Explicit body or script overrides are applied later.
    public static let inactivePresetSamplers: [String: [String: Double]] = {
        let chat: [String: Double] = ["top_k": 0, "top_p": 0, "seed": -1]
        var gemini = chat
        // These neutral controls have no GenerateContent counterpart.
        gemini["min_p"] = 0
        gemini["top_a"] = 0
        gemini["repetition_penalty"] = 1
        return [StoryModelProtocol.chat.rawValue: chat, StoryModelProtocol.gemini.rawValue: gemini]
    }()

    func inheritedSampling(for kind: StoryModelProtocol) throws -> [String: NSNumber] {
        var values: [String: NSNumber] = [:]
        let inactive = Self.inactivePresetSamplers[kind.rawValue]
        for (key, raw) in parameters where chatFormat?.customExcludeBodyKeys?.contains(key) != true {
            guard let number = StoryPresetSampling.value(for: key, raw: raw) else {
                throw StoryGenerationError.unsupported
            }
            if inactive?[key] == number.doubleValue { continue }
            values[key] = number
        }
        return values
    }
}

/// Only these two numeric values are exposed to browser extensions.
/// Credentials, headers and custom provider body fields never enter this projection.
public struct StoryTavernTokenLimits: Equatable, Sendable {
    public let context: Int?
    public let response: Int?

    public init(runtime: StoryModelRuntimeSettings = .init(), preset: StoryPresetVersion?) throws {
        let controls = try StoryRequestParameters(runtime: runtime, preset: preset)
        context = controls.maxContext
        response = controls.maxResponse
    }
}

/// Resolve provider controls once. The same result drives macros, world info,
/// the history budget, the preview and the bytes passed to the model adapter.
struct StoryRequestParameters {
    private let values: [String: Any]
    private let removed: Set<String>
    let unmappedPresetControls: [String]
    let maxContext: Int?
    var promptBudget: Int? {
        maxContext.map { max(0, $0 - max(0, maxResponse ?? 0)) }
    }

    init(runtime: StoryModelRuntimeSettings, preset: StoryPresetVersion?) throws {
        // A locally chosen model window takes precedence even for an imported
        // preset. Keep an unspecified window unspecified instead of inventing a limit.
        maxContext = runtime.contextWindow.flatMap { $0 > 0 ? $0 : nil }
            ?? (preset?.chatFormat?.maxContext).flatMap { $0 > 0 ? $0 : nil }
        var body: [String: Any] = [:]
        if let n = runtime.defaultTemperature { body["temperature"] = n }
        if let n = runtime.defaultTopP { body["top_p"] = n }
        if let n = runtime.defaultFrequencyPenalty { body["frequency_penalty"] = n }
        if let n = runtime.defaultPresencePenalty { body["presence_penalty"] = n }
        if let n = runtime.defaultMaxTokens, preset?.parameters["max_tokens"] == nil {
            guard n > 0 else { throw StoryGenerationError.unsupported }
            body["max_tokens"] = n
        }
        let kind = runtime.protocolSettings.kind
        if let preset { body.merge(try preset.inheritedSampling(for: kind)) { _, value in value } }
        if let localMax = runtime.defaultMaxTokens, localMax > 0,
           let presetMax = body["max_tokens"] as? NSNumber, presetMax.intValue > localMax {
            body["max_tokens"] = NSNumber(value: localMax)
        }
        let format = preset?.chatFormat
        if let effort = format?.reasoningEffort, !["auto", "none", "off", ""].contains(effort.lowercased()) {
            body["reasoning_effort"] = effort
        }
        if let raw = format?.customIncludeBodyJSON,
           let included = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] {
            // An explicit provider-native key takes precedence over the inherited alias.
            if included["max_completion_tokens"] != nil && included["max_tokens"] == nil {
                body.removeValue(forKey: "max_tokens")
            }
            for (key, value) in included where !StoryPresetParser.disallowedPassthroughBodyKeys.contains(key) {
                body[key] = value
            }
        }
        var excluded = Set(format?.customExcludeBodyKeys ?? []).subtracting(["messages", "model"])
        for key in excluded { body.removeValue(forKey: key) }
        if let effort = runtime.protocolSettings.reasoningEffort {
            effort.apply(to: &body)
            if effort == .providerDefault { excluded.insert("reasoning_effort") }
            else { excluded.remove("reasoning_effort") }
        }
        // Text and Gemini already resolve both aliases to one output field.
        // Resolve at the same point as the budget, before starting any hook.
        if kind != .chat, body["max_completion_tokens"] != nil { body.removeValue(forKey: "max_tokens") }
        // Resolve the preset's overrides and exclusions first. A control the
        // native encoder cannot represent must not reappear as a page edit.
        // Explicit plugin edits are still validated by the wire adapter.
        unmappedPresetControls = kind == .gemini ? body.keys.filter {
            Self.isScalarControl($0) && StoryModelWire.geminiFields[$0] == nil
        }.sorted() : []
        for key in unmappedPresetControls { body.removeValue(forKey: key) }
        guard JSONSerialization.isValidJSONObject(body) else { throw StoryGenerationError.unsupported }
        values = body
        removed = excluded
    }

    var maxResponse: Int? {
        let value = values["max_completion_tokens"] ?? values["max_tokens"]
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            return Int(n.stringValue) ?? Int(exactly: n.doubleValue)
        }
        return (value as? String).flatMap(Int.init)
    }

    func apply(to payload: inout [String: Any]) {
        payload.merge(values) { _, included in included }
        for key in removed { payload.removeValue(forKey: key) }
    }

    private static func isScalarControl(_ key: String) -> Bool {
        StoryPresetSampling.supports(key) || key == "max_completion_tokens" || key == "reasoning_effort"
    }

    /// Describe only scalar controls actually carried by this wire protocol.
    func preview(for kind: StoryModelProtocol) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in values {
            guard Self.isScalarControl(key) else { continue }
            let target: String
            if kind == .gemini {
                guard let alias = StoryModelWire.geminiFields[key] else { continue }
                target = alias
            } else {
                target = kind == .text && key == "max_completion_tokens" ? "max_tokens" : key
            }
            if let number = value as? NSNumber { result[target] = number.stringValue }
            else if let string = value as? String { result[target] = string }
        }
        return result
    }
}
