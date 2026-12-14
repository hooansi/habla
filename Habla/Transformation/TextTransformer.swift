import Foundation

/// Context blocks that an AI mode can inject alongside the transcript.
struct TransformContext: Sendable {
    var appName: String?
    var selectedText: String?
    var clipboard: String?
    /// The speaker's own name, so AI modes can sign off with it instead of a "[Your Name]" placeholder.
    var userName: String?
}

/// Applies a mode's optional AI transformation to a raw transcript.
/// `onProgress` receives a rising per-call token count on engines that
/// can report one (the llama path). Nil means the caller needs none.
/// Engines with no token surface ignore it.
protocol TextTransformer: Sendable {
    func transform(_ text: String, mode: Mode, context: TransformContext,
                   onProgress: (@Sendable (Int) -> Void)?) async throws -> String
}

extension TextTransformer {
    /// Caller that needs no progress report.
    func transform(_ text: String, mode: Mode, context: TransformContext) async throws -> String {
        try await transform(text, mode: mode, context: context, onProgress: nil)
    }
}

/// Used for raw modes and whenever AI is unavailable: returns the text unchanged.
struct PassthroughTransformer: TextTransformer {
    func transform(_ text: String, mode: Mode, context: TransformContext,
                   onProgress: (@Sendable (Int) -> Void)?) async throws -> String { text }
}
