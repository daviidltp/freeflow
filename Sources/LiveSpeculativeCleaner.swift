import Foundation
import os.log

private let speculativeCleanLog = OSLog(subsystem: "com.zachlatta.freeflow", category: "LiveSpeculativeCleaner")

/// Conservative heuristics that decide (1) whether a trailing segment may be
/// self-correcting an earlier clause, and (2) whether a short, already-punctuated
/// Deepgram Nova-3 utterance can safely bypass a redundant post-release LLM call
/// to keep ~80-120 ms total latency without sacrificing LLM-level quality.
enum AdaptiveCleanupRouter {
    static let maxCleanShortWordCount = 12

    private static let singleWordCorrectionTriggers: Set<String> = [
        "perdon", "espera", "rectifico", "corrijo", "digo",
        "actually", "sorry", "wait", "correction", "nevermind",
    ]

    private static let phraseCorrectionTriggers: [String] = [
        "mejor dicho", "quiero decir", "o sea", "bueno no", "no no",
        "no en realidad", "en realidad", "borra eso", "quita eso",
        "olvidalo", "mas bien", "i mean", "scratch that", "never mind",
        "change that", "or rather", "no wait", "no perdon", "no espera",
    ]

    private static let leadingCorrectionStarts: [String] = [
        "no ", "no,", "no.", "perdon", "espera", "mejor", "digo",
        "bueno", "o sea", "quiero decir", "borra", "quita", "rectifico",
        "corrijo", "actually", "sorry", "wait", "i mean", "scratch that",
        "never mind", "nevermind", "rather", "instead", "correction",
    ]

    private static let singleWordFillerOrCueTriggers: Set<String> = [
        // Fillers / hesitations
        "eh", "ehh", "em", "emm", "mmm", "uh", "uhh", "um", "umm", "hmm", "erm",
        // Spoken punctuation / list / developer syntax cues (ES & EN)
        "coma", "punto", "parrafo", "lista", "guion", "barra", "arroba",
        "asterisco", "comillas", "parentesis", "primero", "segundo", "tercero",
        "comma", "period", "colon", "semicolon", "newline", "paragraph",
        "bullet", "list", "underscore", "dash", "slash", "backslash",
        "quote", "parenthesis", "first", "second", "third",
    ]

    private static let phraseFillerOrCueTriggers: [String] = [
        "pues nada", "a ver", "dos puntos", "punto y coma",
        "nueva linea", "salto de linea", "new line",
    ]

    private static let emailBundleFragments: [String] = [
        "com.apple.mail", "com.microsoft.outlook", "com.superhuman",
        "com.readdle.smartemail", "org.mozilla.thunderbird", "com.mimestream",
    ]

    private static let emailAppOrTitleFragments: [String] = [
        "mail", "gmail", "outlook", "superhuman", "spark",
        "thunderbird", "proton mail", "fastmail", "mimestream",
    ]

    static func normalizedForMatching(_ text: String) -> String {
        text
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizedTokens(_ normalized: String) -> [String] {
        normalized
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func containsWholePhrase(_ normalized: String, phrase: String) -> Bool {
        let padded = " \(normalizedTokens(normalized).joined(separator: " ")) "
        return padded.contains(" \(phrase) ")
    }

    static func containsSelfCorrectionCue(_ text: String) -> Bool {
        let norm = normalizedForMatching(text)
        guard !norm.isEmpty else { return false }
        let tokens = normalizedTokens(norm)
        if tokens.contains(where: { singleWordCorrectionTriggers.contains($0) }) {
            return true
        }
        if phraseCorrectionTriggers.contains(where: { containsWholePhrase(norm, phrase: $0) }) {
            return true
        }
        // Mid-sentence or cross-sentence explicit negation correction:
        // "martes, no, jueves" / "Quedamos el martes. No, el jueves." / "martes. No el jueves."
        let negationSeparators = [
            ", no,", ", no ", "— no ", " - no ",
            ". no,", ". no ", "? no,", "! no,", "; no,", "; no ",
        ]
        if negationSeparators.contains(where: { norm.contains($0) }) {
            return true
        }
        return false
    }

    static func startsWithSelfCorrectionCue(_ text: String) -> Bool {
        let norm = normalizedForMatching(text)
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        guard !norm.isEmpty else { return false }
        if containsSelfCorrectionCue(text) {
            return true
        }
        for prefix in leadingCorrectionStarts {
            if norm == prefix.trimmingCharacters(in: .whitespacesAndNewlines) || norm.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    static func containsFillerOrFormattingCue(_ text: String) -> Bool {
        let norm = normalizedForMatching(text)
        guard !norm.isEmpty else { return false }
        let tokens = normalizedTokens(norm)
        if tokens.contains(where: { singleWordFillerOrCueTriggers.contains($0) }) {
            return true
        }
        if phraseFillerOrCueTriggers.contains(where: { containsWholePhrase(norm, phrase: $0) }) {
            return true
        }
        // Consecutive duplicate word ("el el", "quiero quiero", "the the")
        if tokens.count >= 2 {
            for index in 1..<tokens.count where tokens[index] == tokens[index - 1] {
                return true
            }
        }
        return false
    }

    static func isEmailApp(appName: String?, bundleIdentifier: String?, windowTitle: String?) -> Bool {
        if let bundle = bundleIdentifier?.lowercased(),
           emailBundleFragments.contains(where: { bundle.contains($0) }) {
            return true
        }
        let combined = [appName, windowTitle]
            .compactMap { $0?.lowercased() }
            .joined(separator: " ")
        guard !combined.isEmpty else { return false }
        let words = combined.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return emailAppOrTitleFragments.contains { fragment in
            if fragment.contains(" ") {
                return combined.contains(fragment)
            }
            return words.contains(fragment)
        }
    }

    static func canSkipLLMForCleanShortStream(
        transcript: String,
        usedDeepgramStream: Bool,
        outputLanguage: String,
        styleInstruction: String?,
        customSystemPrompt: String,
        appName: String?,
        bundleIdentifier: String?,
        windowTitle: String?
    ) -> Bool {
        guard usedDeepgramStream else { return false }
        guard outputLanguage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard (styleInstruction?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty else { return false }
        guard customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard !isEmailApp(appName: appName, bundleIdentifier: bundleIdentifier, windowTitle: windowTitle) else { return false }

        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"), !trimmed.contains("\r") else { return false }

        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard (1...maxCleanShortWordCount).contains(words.count) else { return false }

        // Require Deepgram smart_format capitalization and terminal punctuation.
        guard let lastChar = trimmed.last, lastChar == "." || lastChar == "?" || lastChar == "!" else {
            return false
        }
        let firstLetter = trimmed.first(where: { $0.isLetter })
        guard let firstLetter, firstLetter.isUppercase else { return false }

        // Do not skip if English standalone lowercase "i" or "i'" needs capitalization.
        if trimmed.contains(" i ") || trimmed.contains(" i'") || trimmed.hasPrefix("i ") || trimmed.hasPrefix("i'") {
            return false
        }

        if containsSelfCorrectionCue(trimmed) { return false }
        if containsFillerOrFormattingCue(trimmed) { return false }
        return true
    }

    static func endsWithSentencePunctuation(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
        return last == "." || last == "?" || last == "!"
    }
}

/// Runs speculative background LLM cleanup on finalized Deepgram WebSocket segments
/// while the user is still speaking so stop-to-paste latency stays near-instant even
/// on long dictations, while preserving cross-sentence self-corrections.
actor LiveSpeculativeCleaner {
    typealias CleanOperation = @Sendable (String) async throws -> PostProcessingResult

    enum ResolutionStrategy: Equatable, Sendable {
        case speculativeCompletedHit
        case speculativeInFlightHit
        case settledPrefixPlusCleanTail
        case settledPrefixPlusLLMTail
        case cleanShortFastPath
        case fullLLM
    }

    struct Resolution: Sendable {
        let result: PostProcessingResult
        let strategy: ResolutionStrategy
    }

    static let defaultDebounceNanoseconds: UInt64 = 250_000_000
    static let defaultSettledMinWords = 20
    static let defaultMaxSpeculativeCalls = 4

    private let clean: CleanOperation
    private let debounceNanoseconds: UInt64
    private let settledMinWords: Int
    private let maxSpeculativeCalls: Int

    private var cancelled = false
    private var speculativeCallsLaunched = 0
    private var latestSegments: [String] = []
    private var debounceTask: Task<Void, Never>?
    private var wholeInFlight: (rawText: String, task: Task<PostProcessingResult, Error>)?
    private var wholeCompleted: (rawText: String, result: PostProcessingResult)?

    private var settledSegmentCount = 0
    private var settledRawText = ""
    private var settledCleanedText = ""
    private var settledPrompt = ""
    private var prefixInFlight: (endIndex: Int, rawSlice: String, task: Task<PostProcessingResult, Error>)?
    private var fallbackInFlightTask: Task<PostProcessingResult, Error>?

    init(
        debounceNanoseconds: UInt64 = defaultDebounceNanoseconds,
        settledMinWords: Int = defaultSettledMinWords,
        maxSpeculativeCalls: Int = defaultMaxSpeculativeCalls,
        clean: @escaping CleanOperation
    ) {
        self.debounceNanoseconds = debounceNanoseconds
        self.settledMinWords = settledMinWords
        self.maxSpeculativeCalls = maxSpeculativeCalls
        self.clean = clean
    }

    /// Called whenever Deepgram emits an updated ordered snapshot of finalized segments.
    func updateFinalizedSegments(_ segments: [String]) {
        guard !cancelled else { return }
        let normalized = segments
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !normalized.isEmpty, normalized != latestSegments else { return }
        latestSegments = normalized

        let fullRaw = DeepgramRealtimeService.join(normalized)
        if let wholeInFlight, wholeInFlight.rawText != fullRaw {
            wholeInFlight.task.cancel()
            self.wholeInFlight = nil
        }

        // 1. For multi-segment dictations, settle completed earlier sentences in the background
        //    while leaving the newest segment unsettled so immediate edits stay intact.
        maybeLaunchSettledPrefix(for: normalized)

        // 2. Schedule a debounced speculative cleanup of the full finalized transcript so if the
        //    user pauses briefly before releasing the shortcut, cleanup is already done or in flight.
        debounceTask?.cancel()
        let delay = debounceNanoseconds
        debounceTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled else { return }
            await self?.launchSpeculativeWholeIfEligible()
        }
    }

    /// Resolves the final cleaned transcript once recording stops, reusing any exact
    /// speculative hit, in-flight task, or settled prefix whenever safe.
    func resolve(
        finalRawTranscript: String,
        canSkipCleanShortTail: @Sendable (String) -> Bool,
        fallbackClean: @escaping CleanOperation,
        onAwaitInFlight: (@Sendable () -> Void)? = nil
    ) async throws -> Resolution {
        guard !cancelled else {
            throw CancellationError()
        }
        try Task.checkCancellation()

        debounceTask?.cancel()
        debounceTask = nil

        let trimmedFinal = finalRawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedFinal.isEmpty else {
            cancelAllBackgroundTasks()
            return Resolution(result: PostProcessingResult(transcript: "", prompt: ""), strategy: .cleanShortFastPath)
        }

        // Path 1: exact completed speculative hit -> 0 ms post-processing wait.
        if let wholeCompleted, wholeCompleted.rawText == trimmedFinal {
            cancelAllBackgroundTasks()
            return Resolution(result: wholeCompleted.result, strategy: .speculativeCompletedHit)
        }

        // Path 2: exact in-flight speculative hit -> keep task stored while awaiting so a
        // concurrent `cancel()` still cancels the underlying LLM request immediately.
        if let inFlight = wholeInFlight, inFlight.rawText == trimmedFinal {
            onAwaitInFlight?()
            do {
                let res = try await withTaskCancellationHandler {
                    try await inFlight.task.value
                } onCancel: {
                    inFlight.task.cancel()
                }
                if wholeInFlight?.rawText == trimmedFinal {
                    wholeInFlight = nil
                }
                guard !cancelled else { throw CancellationError() }
                try Task.checkCancellation()
                cancelAllBackgroundTasks()
                return Resolution(result: res, strategy: .speculativeInFlightHit)
            } catch is CancellationError {
                if wholeInFlight?.rawText == trimmedFinal {
                    wholeInFlight = nil
                }
                cancelAllBackgroundTasks()
                throw CancellationError()
            } catch {
                if wholeInFlight?.rawText == trimmedFinal {
                    wholeInFlight = nil
                }
                guard !cancelled else { throw CancellationError() }
                // Fall through to settled prefix or fresh fallbackClean on transient speculative error.
            }
        } else {
            wholeInFlight?.task.cancel()
            wholeInFlight = nil
        }

        // Path 3: if an in-flight prefix covers a clean prefix of trimmedFinal and neither
        // the slice nor the tail has a self-correction cue, await it while keeping it stored
        // so concurrent `cancel()` can still abort it.
        if let pendingPrefix = prefixInFlight {
            let candidateRaw = Self.joinParts([settledRawText, pendingPrefix.rawSlice])
            let sliceHasCorrection = !settledRawText.isEmpty && AdaptiveCleanupRouter.startsWithSelfCorrectionCue(pendingPrefix.rawSlice)
            if !sliceHasCorrection,
               let tail = Self.extractSafeTail(full: trimmedFinal, prefix: candidateRaw),
               !AdaptiveCleanupRouter.startsWithSelfCorrectionCue(tail) {
                onAwaitInFlight?()
                do {
                    let sliceResult = try await withTaskCancellationHandler {
                        try await pendingPrefix.task.value
                    } onCancel: {
                        pendingPrefix.task.cancel()
                    }
                    guard !cancelled else {
                        clearFailedPrefix(endIndex: pendingPrefix.endIndex)
                        throw CancellationError()
                    }
                    try Task.checkCancellation()
                    // Idempotent: if the background watcher already recorded this prefix while we
                    // were suspended, recordSettledPrefix is a no-op so the prefix is never duplicated.
                    recordSettledPrefix(
                        endIndex: pendingPrefix.endIndex,
                        rawSlice: pendingPrefix.rawSlice,
                        result: sliceResult
                    )
                } catch is CancellationError {
                    if prefixInFlight?.endIndex == pendingPrefix.endIndex {
                        prefixInFlight = nil
                    }
                    cancelAllBackgroundTasks()
                    throw CancellationError()
                } catch {
                    if prefixInFlight?.endIndex == pendingPrefix.endIndex {
                        prefixInFlight = nil
                    }
                    guard !cancelled else { throw CancellationError() }
                    // Ignore transient speculative prefix failure; resolve falls back cleanly.
                }
            } else {
                pendingPrefix.task.cancel()
                prefixInFlight = nil
            }
        }

        guard !cancelled else {
            throw CancellationError()
        }
        try Task.checkCancellation()

        // Reuse settled prefix if trimmedFinal starts with it and the remaining tail is not a self-correction.
        if !settledRawText.isEmpty,
           let tailRaw = Self.extractSafeTail(full: trimmedFinal, prefix: settledRawText),
           !AdaptiveCleanupRouter.startsWithSelfCorrectionCue(tailRaw) {
            if tailRaw.isEmpty {
                return Resolution(
                    result: PostProcessingResult(transcript: settledCleanedText, prompt: settledPrompt),
                    strategy: .speculativeCompletedHit
                )
            }
            if canSkipCleanShortTail(tailRaw) {
                let stitched = Self.joinParts([settledCleanedText, tailRaw])
                return Resolution(
                    result: PostProcessingResult(transcript: stitched, prompt: settledPrompt),
                    strategy: .settledPrefixPlusCleanTail
                )
            }
            let tailResult = try await runFallbackClean(tailRaw, using: fallbackClean)
            let stitched = Self.joinParts([settledCleanedText, tailResult.transcript])
            return Resolution(
                result: PostProcessingResult(transcript: stitched, prompt: tailResult.prompt),
                strategy: .settledPrefixPlusLLMTail
            )
        }

        // Path 4: short, already-punctuated clean Deepgram stream with zero cues -> 0 ms LLM wait.
        if canSkipCleanShortTail(trimmedFinal) {
            return Resolution(
                result: PostProcessingResult(
                    transcript: trimmedFinal,
                    prompt: "Model: fast-path\n\n[FastPath]\nClean short Deepgram stream bypassed redundant LLM call."
                ),
                strategy: .cleanShortFastPath
            )
        }

        // Path 5: standard full LLM cleanup.
        let fullResult = try await runFallbackClean(trimmedFinal, using: fallbackClean)
        return Resolution(result: fullResult, strategy: .fullLLM)
    }

    func cancel() {
        cancelled = true
        cancelAllBackgroundTasks()
    }

    // MARK: - Private helpers

    private func runFallbackClean(
        _ slice: String,
        using fallbackClean: @escaping CleanOperation
    ) async throws -> PostProcessingResult {
        guard !cancelled else { throw CancellationError() }
        try Task.checkCancellation()
        let task = Task<PostProcessingResult, Error> {
            try await fallbackClean(slice)
        }
        fallbackInFlightTask = task
        defer {
            if fallbackInFlightTask == task {
                fallbackInFlightTask = nil
            }
        }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        guard !cancelled else { throw CancellationError() }
        try Task.checkCancellation()
        return result
    }

    private func cancelAllBackgroundTasks() {
        debounceTask?.cancel()
        debounceTask = nil
        wholeInFlight?.task.cancel()
        wholeInFlight = nil
        prefixInFlight?.task.cancel()
        prefixInFlight = nil
        fallbackInFlightTask?.cancel()
        fallbackInFlightTask = nil
    }

    private func maybeLaunchSettledPrefix(for segments: [String]) {
        guard !cancelled,
              prefixInFlight == nil,
              speculativeCallsLaunched < maxSpeculativeCalls,
              segments.count >= 2 else { return }

        // Keep at least the newest segment unsettled so immediate self-corrections stay together.
        let maxCandidateEnd = segments.count - 1
        guard maxCandidateEnd > settledSegmentCount else { return }

        var chosenEnd: Int?
        for candidateEnd in stride(from: maxCandidateEnd, through: settledSegmentCount + 1, by: -1) {
            guard AdaptiveCleanupRouter.endsWithSentencePunctuation(segments[candidateEnd - 1]) else {
                continue
            }
            let sliceWords = segments[settledSegmentCount..<candidateEnd]
                .reduce(0) { $0 + $1.split(whereSeparator: { $0.isWhitespace }).count }
            if sliceWords >= settledMinWords {
                chosenEnd = candidateEnd
                break
            }
        }
        guard let endIndex = chosenEnd else { return }

        let rawSlice = DeepgramRealtimeService.join(Array(segments[settledSegmentCount..<endIndex]))
        guard !rawSlice.isEmpty else { return }

        // If we already settled an earlier prefix and the newly added slice itself contains a
        // self-correction cue, it may be correcting that earlier prefix: invalidate the settled
        // prefix instead of cleaning the slice in isolation.
        if settledSegmentCount > 0 && AdaptiveCleanupRouter.startsWithSelfCorrectionCue(rawSlice) {
            settledSegmentCount = 0
            settledRawText = ""
            settledCleanedText = ""
            settledPrompt = ""
            return
        }

        let trailingText = DeepgramRealtimeService.join(Array(segments[endIndex...]))
        if AdaptiveCleanupRouter.startsWithSelfCorrectionCue(trailingText) {
            return
        }

        speculativeCallsLaunched += 1
        let cleanOp = clean
        let task = Task<PostProcessingResult, Error> {
            try await cleanOp(rawSlice)
        }
        prefixInFlight = (endIndex: endIndex, rawSlice: rawSlice, task: task)

        Task { [weak self] in
            guard let result = try? await task.value else {
                await self?.clearFailedPrefix(endIndex: endIndex)
                return
            }
            await self?.recordSettledPrefix(endIndex: endIndex, rawSlice: rawSlice, result: result)
        }
    }

    private func clearFailedPrefix(endIndex: Int) {
        if prefixInFlight?.endIndex == endIndex {
            prefixInFlight = nil
        }
    }

    private func recordSettledPrefix(endIndex: Int, rawSlice: String, result: PostProcessingResult) {
        guard !cancelled, prefixInFlight?.endIndex == endIndex, endIndex > settledSegmentCount else { return }
        prefixInFlight = nil
        settledSegmentCount = endIndex
        settledRawText = Self.joinParts([settledRawText, rawSlice])
        settledCleanedText = Self.joinParts([settledCleanedText, result.transcript])
        settledPrompt = result.prompt
        os_log(.info, log: speculativeCleanLog, "Settled live prefix (%d segments)", endIndex)
    }

    private func launchSpeculativeWholeIfEligible() {
        guard !cancelled,
              speculativeCallsLaunched < maxSpeculativeCalls,
              !latestSegments.isEmpty else { return }

        let fullRaw = DeepgramRealtimeService.join(latestSegments)
        guard !fullRaw.isEmpty,
              wholeCompleted?.rawText != fullRaw,
              wholeInFlight?.rawText != fullRaw else { return }

        let cleanOp = clean
        let usePrefix = !settledRawText.isEmpty && latestSegments.count > settledSegmentCount
        let settledCleanSnapshot = settledCleanedText
        let tailSlice = usePrefix
            ? DeepgramRealtimeService.join(Array(latestSegments[settledSegmentCount...]))
            : ""
        let canCleanTailOnly = usePrefix
            && !tailSlice.isEmpty
            && !AdaptiveCleanupRouter.startsWithSelfCorrectionCue(tailSlice)

        speculativeCallsLaunched += 1
        let task = Task<PostProcessingResult, Error> {
            if canCleanTailOnly {
                let tailResult = try await cleanOp(tailSlice)
                let stitched = Self.joinParts([settledCleanSnapshot, tailResult.transcript])
                return PostProcessingResult(transcript: stitched, prompt: tailResult.prompt)
            }
            return try await cleanOp(fullRaw)
        }
        wholeInFlight = (rawText: fullRaw, task: task)

        Task { [weak self] in
            guard let result = try? await task.value else {
                await self?.clearFailedWhole(rawText: fullRaw)
                return
            }
            await self?.recordCompletedWhole(rawText: fullRaw, result: result)
        }
    }

    private func clearFailedWhole(rawText: String) {
        if wholeInFlight?.rawText == rawText {
            wholeInFlight = nil
        }
    }

    private func recordCompletedWhole(rawText: String, result: PostProcessingResult) {
        guard !cancelled else { return }
        if wholeInFlight?.rawText == rawText {
            wholeInFlight = nil
        }
        wholeCompleted = (rawText: rawText, result: result)
    }

    /// Returns the remaining tail if `full` starts with `prefix` at a clean whitespace boundary
    /// (or empty string if `full == prefix`), or `nil` if `prefix` is not a clean prefix.
    private static func extractSafeTail(full: String, prefix: String) -> String? {
        if full == prefix { return "" }
        guard full.hasPrefix(prefix) else { return nil }
        let afterPrefix = full[prefix.endIndex...]
        guard let first = afterPrefix.first, first.isWhitespace else { return nil }
        return afterPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func joinParts(_ parts: [String]) -> String {
        parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// Bridges the async `startContextCapture()` started after audio capture opens into
/// `LiveSpeculativeCleaner` so speculative LLM cleanups always receive the real recording
/// `AppContext` (never an uninitialized nil snapshot) and unblock immediately on cancel.
actor LiveSessionContextBridge {
    private var attached = false
    private var cancelled = false
    private var capturedContext: AppContext?
    private var contextTask: Task<AppContext?, Never>?
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]

    func attach(captured: AppContext?, task: Task<AppContext?, Never>?) {
        guard !cancelled else { return }
        attached = true
        capturedContext = captured
        contextTask = task
        let pending = Array(waiters.values)
        waiters.removeAll(keepingCapacity: false)
        for waiter in pending {
            waiter.resume()
        }
    }

    func cancel() {
        cancelled = true
        let pending = Array(waiters.values)
        waiters.removeAll(keepingCapacity: false)
        for waiter in pending {
            waiter.resume(throwing: CancellationError())
        }
    }

    private func cancelWaiter(id: UUID) {
        if let waiter = waiters.removeValue(forKey: id) {
            waiter.resume(throwing: CancellationError())
        }
    }

    func awaitContext(fallback: @Sendable () -> AppContext) async throws -> AppContext {
        if cancelled { throw CancellationError() }
        try Task.checkCancellation()
        if !attached {
            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if cancelled || Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if attached {
                        continuation.resume()
                    } else {
                        waiters[waiterID] = continuation
                    }
                }
            } onCancel: {
                Task { await self.cancelWaiter(id: waiterID) }
            }
        }
        if cancelled { throw CancellationError() }
        try Task.checkCancellation()
        if let capturedContext {
            return capturedContext
        }
        if let contextTask, let resolved = await contextTask.value {
            return resolved
        }
        return fallback()
    }
}
