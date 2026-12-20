import Foundation
import os

enum LiveSpeculativeCleanerTests {
    static func run() async {
        testAdaptiveRouterSafety()
        await testSpeculativeCompletedHit()
        await testSpeculativeInFlightHit()
        await testSettledPrefixWithCleanShortTail()
        await testSettledPrefixDiscardedOnSelfCorrectionTail()
        await testMaxSpeculativeCallsBounded()
        await testCancelAbortsBackgroundWork()
        await testCloudflareDynamicMaxTokens()
    }

    private static func testAdaptiveRouterSafety() {
        func canSkip(
            _ text: String,
            stream: Bool = true,
            outputLanguage: String = "",
            style: String? = nil,
            customPrompt: String = "",
            appName: String? = "T3 Code",
            bundleID: String? = "com.t3.code",
            windowTitle: String? = "FreeFlow"
        ) -> Bool {
            AdaptiveCleanupRouter.canSkipLLMForCleanShortStream(
                transcript: text,
                usedDeepgramStream: stream,
                outputLanguage: outputLanguage,
                styleInstruction: style,
                customSystemPrompt: customPrompt,
                appName: appName,
                bundleIdentifier: bundleID,
                windowTitle: windowTitle
            )
        }

        // Clean short Deepgram utterances safely bypass redundant LLM wait.
        TestSupport.expect(canSkip("Vale, haz el commit y súbelo a main."), "Clean Spanish short command skips LLM")
        TestSupport.expect(canSkip("¿Puedes revisar el PR #21?"), "Clean Spanish question skips LLM")
        TestSupport.expect(canSkip("Looks great, merge it now!"), "Clean English short reply skips LLM")

        // Non-Deepgram stream never skips.
        TestSupport.expect(!canSkip("Vale, haz el commit.", stream: false), "Non-streamed audio must not skip")

        // Self-corrections MUST route to LLM.
        TestSupport.expect(!canSkip("Revisa configuración, no perdón, migraciones."), "Spanish self-correction must use LLM")
        TestSupport.expect(!canSkip("Quedamos el martes, no, el jueves."), "Mid-sentence negation correction must use LLM")
        TestSupport.expect(!canSkip("Send it to Ana, actually to Luis."), "English self-correction must use LLM")
        TestSupport.expect(!canSkip("Espera, mejor usa Cloudflare."), "Leading correction cue must use LLM")

        // Fillers, stutters, and formatting cues MUST route to LLM.
        TestSupport.expect(!canSkip("Eh, haz el commit."), "Filler 'eh' must use LLM")
        TestSupport.expect(!canSkip("Quiero quiero revisar esto."), "Consecutive duplicate word must use LLM")
        TestSupport.expect(!canSkip("Primero revisa los tests."), "List cue 'primero' must use LLM")
        TestSupport.expect(!canSkip("Pon coma y nueva línea."), "Spoken punctuation must use LLM")

        // Context / preference overrides MUST route to LLM.
        TestSupport.expect(!canSkip("Nos vemos mañana.", appName: "Mail", bundleID: "com.apple.mail"), "Mail app must use LLM")
        TestSupport.expect(!canSkip("Nos vemos mañana.", windowTitle: "Inbox - Gmail"), "Webmail title must use LLM")
        TestSupport.expect(!canSkip("Nos vemos mañana.", outputLanguage: "en"), "Translation must use LLM")
        TestSupport.expect(!canSkip("Nos vemos mañana.", style: "Formal"), "Style override must use LLM")
        TestSupport.expect(!canSkip("Nos vemos mañana.", customPrompt: "Custom"), "Custom prompt must use LLM")

        // Formatting anomalies and longer texts MUST route to LLM.
        TestSupport.expect(!canSkip("vale haz el commit."), "Lowercase start must use LLM")
        TestSupport.expect(!canSkip("Vale haz el commit"), "Missing terminal punctuation must use LLM")
        TestSupport.expect(!canSkip("Today i want to ship this."), "Lowercase standalone 'i' must use LLM")
        TestSupport.expect(
            !canSkip("Uno dos tres cuatro cinco seis siete ocho nueve diez once doce trece."),
            ">12 words must use LLM"
        )
    }

    private static func testSpeculativeCompletedHit() async {
        let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 20_000_000,
            settledMinWords: 20,
            maxSpeculativeCalls: 4
        ) { slice in
            calls.withLock { $0.append(slice) }
            return PostProcessingResult(transcript: "CLEAN(\(slice))", prompt: "Model: test-70b")
        }

        await cleaner.updateFinalizedSegments(["Eh, revisa migraciones."])
        try? await Task.sleep(nanoseconds: 80_000_000)

        do {
            let resolution = try await cleaner.resolve(
                finalRawTranscript: "Eh, revisa migraciones.",
                canSkipCleanShortTail: { _ in false },
                fallbackClean: { slice in
                    calls.withLock { $0.append("FALLBACK:\(slice)") }
                    return PostProcessingResult(transcript: "FALLBACK(\(slice))", prompt: "Model: test-70b")
                }
            )
            TestSupport.expectEqual(resolution.strategy, .speculativeCompletedHit)
            TestSupport.expectEqual(resolution.result.transcript, "CLEAN(Eh, revisa migraciones.)")
            let recordedCalls = calls.withLock { $0 }
            TestSupport.expectEqual(recordedCalls, ["Eh, revisa migraciones."])
        } catch {
            TestSupport.expect(false, "Speculative completed hit failed: \(error)")
        }
    }

    private static func testSpeculativeInFlightHit() async {
        let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 10_000_000,
            settledMinWords: 20,
            maxSpeculativeCalls: 4
        ) { slice in
            calls.withLock { $0.append(slice) }
            try await Task.sleep(nanoseconds: 120_000_000)
            return PostProcessingResult(transcript: "CLEAN(\(slice))", prompt: "Model: test-70b")
        }

        await cleaner.updateFinalizedSegments(["Eh, cambia esto."])
        try? await Task.sleep(nanoseconds: 45_000_000) // Debounce fired; clean is in flight.

        do {
            let resolution = try await cleaner.resolve(
                finalRawTranscript: "Eh, cambia esto.",
                canSkipCleanShortTail: { _ in false },
                fallbackClean: { slice in
                    calls.withLock { $0.append("FALLBACK:\(slice)") }
                    return PostProcessingResult(transcript: "FALLBACK(\(slice))", prompt: "Model: test-70b")
                }
            )
            TestSupport.expectEqual(resolution.strategy, .speculativeInFlightHit)
            TestSupport.expectEqual(resolution.result.transcript, "CLEAN(Eh, cambia esto.)")
            let recordedCalls = calls.withLock { $0 }
            TestSupport.expectEqual(recordedCalls, ["Eh, cambia esto."])
        } catch {
            TestSupport.expect(false, "Speculative in-flight hit failed: \(error)")
        }
    }

    private static func testSettledPrefixWithCleanShortTail() async {
        let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        let longSentence = "Estuve revisando todo el sistema de streaming en vivo de Deepgram y funciona extremadamente rápido en el servidor europeo."
        let tail = "Súbelo a main ahora."

        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 500_000_000, // Keep whole-debounce out of the way to test prefix settling cleanly
            settledMinWords: 15,
            maxSpeculativeCalls: 4
        ) { slice in
            calls.withLock { $0.append(slice) }
            return PostProcessingResult(transcript: "CLEAN_PREFIX", prompt: "Model: test-70b")
        }

        await cleaner.updateFinalizedSegments([longSentence, tail])
        try? await Task.sleep(nanoseconds: 60_000_000)

        do {
            let resolution = try await cleaner.resolve(
                finalRawTranscript: "\(longSentence) \(tail)",
                canSkipCleanShortTail: { candidate in
                    AdaptiveCleanupRouter.canSkipLLMForCleanShortStream(
                        transcript: candidate,
                        usedDeepgramStream: true,
                        outputLanguage: "",
                        styleInstruction: nil,
                        customSystemPrompt: "",
                        appName: "T3 Code",
                        bundleIdentifier: "com.t3.code",
                        windowTitle: "FreeFlow"
                    )
                },
                fallbackClean: { slice in
                    calls.withLock { $0.append("FALLBACK:\(slice)") }
                    return PostProcessingResult(transcript: "FALLBACK(\(slice))", prompt: "Model: test-70b")
                }
            )
            TestSupport.expectEqual(resolution.strategy, .settledPrefixPlusCleanTail)
            TestSupport.expectEqual(resolution.result.transcript, "CLEAN_PREFIX \(tail)")
            let recordedCalls = calls.withLock { $0 }
            TestSupport.expectEqual(recordedCalls, [longSentence])
        } catch {
            TestSupport.expect(false, "Settled prefix + clean tail failed: \(error)")
        }
    }

    private static func testSettledPrefixDiscardedOnSelfCorrectionTail() async {
        let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        let longSentence = "Estuve revisando todo el sistema de streaming en vivo de Deepgram y quiero quedar el martes por la tarde."
        let correctionTail = "No, perdón, mejor el jueves."

        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 500_000_000,
            settledMinWords: 15,
            maxSpeculativeCalls: 4
        ) { slice in
            calls.withLock { $0.append("SPEC:\(slice)") }
            return PostProcessingResult(transcript: "PRE_CLEANED", prompt: "Model: test-70b")
        }

        // First settle longSentence with a harmless second segment, then user adds a self-correction at the end.
        await cleaner.updateFinalizedSegments([longSentence, "Vale."])
        try? await Task.sleep(nanoseconds: 60_000_000)

        let fullRaw = "\(longSentence) \(correctionTail)"
        do {
            let resolution = try await cleaner.resolve(
                finalRawTranscript: fullRaw,
                canSkipCleanShortTail: { _ in false },
                fallbackClean: { slice in
                    calls.withLock { $0.append("FULL:\(slice)") }
                    return PostProcessingResult(transcript: "CORRECTED_WHOLE", prompt: "Model: test-70b")
                }
            )
            TestSupport.expectEqual(resolution.strategy, .fullLLM)
            TestSupport.expectEqual(resolution.result.transcript, "CORRECTED_WHOLE")
            let recordedCalls = calls.withLock { $0 }
            TestSupport.expect(recordedCalls.contains("FULL:\(fullRaw)"), "Self-correction must re-clean full transcript")
        } catch {
            TestSupport.expect(false, "Self-correction prefix discard test failed: \(error)")
        }
    }

    private static func testMaxSpeculativeCallsBounded() async {
        let callCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 5_000_000,
            settledMinWords: 100,
            maxSpeculativeCalls: 2
        ) { slice in
            callCount.withLock { $0 += 1 }
            return PostProcessingResult(transcript: slice, prompt: "Model: test-70b")
        }

        for i in 1...6 {
            await cleaner.updateFinalizedSegments(["Segmento \(i)."])
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        let total = callCount.withLock { $0 }
        TestSupport.expect(total <= 2, "Speculative calls must stay within maxSpeculativeCalls bound (got \(total))")
        await cleaner.cancel()
    }

    private static func testCancelAbortsBackgroundWork() async {
        let wasCancelled = OSAllocatedUnfairLock<Bool>(initialState: false)
        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 5_000_000,
            settledMinWords: 100,
            maxSpeculativeCalls: 2
        ) { slice in
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                return PostProcessingResult(transcript: slice, prompt: "Model: test-70b")
            } catch is CancellationError {
                wasCancelled.withLock { $0 = true }
                throw CancellationError()
            }
        }

        await cleaner.updateFinalizedSegments(["Eh, cancela esto."])
        try? await Task.sleep(nanoseconds: 40_000_000)
        await cleaner.cancel()
        try? await Task.sleep(nanoseconds: 30_000_000)
        TestSupport.expect(wasCancelled.withLock { $0 }, "Cancel must abort in-flight speculative cleanup")
    }

    private static func testCloudflareDynamicMaxTokens() async {
        let cfModels = ModelConfiguration.llmModels(forBaseURL: "https://api.cloudflare.com/client/v4/accounts/abc/ai/v1")
        TestSupport.expectEqual(cfModels.first, "@cf/meta/llama-3.3-70b-instruct-fp8-fast")

        let capturedMaxTokens = OSAllocatedUnfairLock<Int?>(initialState: nil)
        let service = PostProcessingService(
            apiKey: "cf-test-key",
            baseURL: "https://api.cloudflare.com/client/v4/accounts/abc/ai/v1",
            preferredModel: "@cf/meta/llama-3.3-70b-instruct-fp8-fast",
            transport: { request in
                if let body = request.httpBody,
                   let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    capturedMaxTokens.withLock { $0 = json["max_tokens"] as? Int }
                }
                let ok = #"{"choices":[{"message":{"content":"Texto largo limpio."}}]}"#.data(using: .utf8)!
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (ok, response)
            }
        )
        let hundredWords = Array(repeating: "palabra", count: 100).joined(separator: " ")
        do {
            _ = try await service.postProcess(
                transcript: hundredWords,
                context: AppContext(
                    appName: "T3 Code",
                    bundleIdentifier: "com.t3.code",
                    windowTitle: nil,
                    selectedText: nil,
                    currentActivity: "",
                    contextSystemPrompt: nil,
                    contextPrompt: nil,
                    screenshotDataURL: nil,
                    screenshotMimeType: nil,
                    screenshotError: nil
                ),
                customVocabulary: ""
            )
            let maxTok = capturedMaxTokens.withLock { $0 }
            TestSupport.expectEqual(maxTok, 400)
        } catch {
            TestSupport.expect(false, "Cloudflare dynamic max_tokens test failed: \(error)")
        }
    }
}
