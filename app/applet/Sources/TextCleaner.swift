import Foundation
import HuggingFace
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Observation
import Tokenizers

enum CleanupMode: String, CaseIterable, Identifiable, Codable {
    case basic
    case advanced

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .basic: return "Basic (Fast Regex)"
        case .advanced: return "Advanced (MLX 3B)"
        }
    }

    var badgeLabel: String {
        switch self {
        case .basic: return "BASIC"
        case .advanced: return "MLX 3B"
        }
    }
}

@MainActor
@Observable
final class TextCleaner {
    private(set) var isAdvancedModelReady = false
    private(set) var modelLoadProgress: Double = 0

    private var modelContainer: ModelContainer?

    private static let strictSystemPrompt = """
    You are a strict speech-to-text post-processor. Your sole job is to clean up raw dictated transcripts.
    Rules:
    1. Remove filler words (um, uh, ah, er, like, you know) and false starts.
    2. Resolve inline self-corrections by keeping only the speaker's intended final phrasing (e.g., "send it Tuesday no wait Wednesday" -> "Send it Wednesday.").
    3. Fix grammar, capitalization, and punctuation while preserving the speaker's exact meaning, tone, and technical terms.
    4. Output ONLY the cleaned text. Never add greetings, explanations, quotes, markdown, or conversational filler.
    """

    func preloadAdvancedModel() async throws {
        guard modelContainer == nil else { return }

        let container = try await LLMModelFactory.shared.loadContainer(
            from: #hubDownloader(),
            using: #huggingFaceTokenizerLoader(),
            configuration: LLMRegistry.llama3_2_3B_4bit
        ) { [weak self] progress in
            Task { @MainActor [weak self] in
                self?.modelLoadProgress = progress.fractionCompleted
            }
        }

        self.modelContainer = container
        self.isAdvancedModelReady = true
    }

    func clean(_ rawText: String, mode: CleanupMode) async -> String {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        switch mode {
        case .basic:
            return cleanBasic(trimmed)
        case .advanced:
            do {
                return try await cleanAdvanced(trimmed)
            } catch {
                return cleanBasic(trimmed)
            }
        }
    }

    func cleanBasic(_ text: String) -> String {
        var result = text

        let fillerCommaRegex = /(?i)(?:,\s*)?\b(?:um+|uh+|ah+|er+|hmm+)\b(?:\s*,)?/
        result = result.replacing(fillerCommaRegex, with: " ")

        result = result.replacing(/\s{2,}/, with: " ")
        result = result.replacing(/\s+([,.;:!?])/, with: "$1")
        result = result.replacing(/,\s*,+/, with: ",")
        result = result.replacing(/^\s*,\s*/, with: "")

        result = result.replacing(/\bi\b/, with: "I")
        result = result.replacing(/\bi('(m|ve|ll|d))\b/, with: { match in
            "I" + match.output.1
        })

        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        result = capitalizeSentences(result)

        return result
    }

    private func capitalizeSentences(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        var chars = Array(input)
        var shouldCapitalize = true

        for i in chars.indices {
            if shouldCapitalize && chars[i].isLetter {
                chars[i] = Character(chars[i].uppercased())
                shouldCapitalize = false
            } else if chars[i] == "." || chars[i] == "!" || chars[i] == "?" {
                shouldCapitalize = true
            } else if !chars[i].isWhitespace {
                shouldCapitalize = false
            }
        }
        return String(chars)
    }

    private func cleanAdvanced(_ text: String) async throws -> String {
        if modelContainer == nil {
            try await preloadAdvancedModel()
        }
        guard let container = modelContainer else {
            return cleanBasic(text)
        }

        let session = ChatSession(
            container,
            instructions: Self.strictSystemPrompt,
            generateParameters: GenerateParameters(
                temperature: 0.0,
                topP: 1.0,
                repetitionPenalty: 1.05
            )
        )

        let response = try await session.respond(to: text)
        let cleaned = response.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? cleanBasic(text) : cleaned
    }
}
