import Foundation
import os

enum LiveSpeculativeCleanerTests {
    /// Deterministic one-shot signal for synchronizing async test steps without sleeps.
    private actor AsyncSignal {
        private var fired = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func signal() {
            guard !fired else { return }
            fired = true
            let pending = waiters
            waiters.removeAll(keepingCapacity: false)
            for waiter in pending {
                waiter.resume()
            }
        }

        func wait() async {
            if fired { return }
            await withCheckedContinuation { continuation in
                if fired {
                    continuation.resume()
                } else {
                    waiters.append(continuation)
                }
            }
        }
    }

    static func run() async {
        testAdaptiveRouterSafety()
        await testSpeculativeCompletedHit()
        await testSpeculativeInFlightHit()
        await testCancelWhileResolveAwaitsInFlight()
        await testCancelAbortsFallbackClean()
        await testResolveAfterCancelThrowsImmediately()
        await testSettledPrefixWithCleanShortTail()
        await testInFlightPrefixNeverDuplicatedWhenResolved()
        await testSettledPrefixDiscardedOnSelfCorrectionTail()
        await testMultiPrefixExpansionInvalidatedOnSliceSelfCorrection()
        await testMaxSpeculativeCallsBounded()
        await testCancelAbortsBackgroundWork()
        await testSessionContextBridgeAttachAndIndividualWaiterCancel()
        await testCloudflareDefaultModelAndDynamicMaxTokens()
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

        // Self-corrections (mid-sentence and cross-sentence) MUST route to LLM.
        TestSupport.expect(!canSkip("Revisa configuración, no perdón, migraciones."), "Spanish self-correction must use LLM")
        TestSupport.expect(!canSkip("Quedamos el martes, no, el jueves."), "Mid-sentence negation correction must use LLM")
        TestSupport.expect(!canSkip("Quedamos el martes. No, el jueves."), "Cross-sentence '. No,' correction must use LLM")
        TestSupport.expect(!canSkip("Quedamos el martes. No el jueves."), "Cross-sentence '. No ' correction must use LLM")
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
        let finishedSignal = AsyncSignal()
        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 0,
            settledMinWords: 20,
            maxSpeculativeCalls: 4
        ) { slice in
            calls.withLock { $0.append(slice) }
            defer { Task { await finishedSignal.signal() } }
            return PostProcessingResult(transcript: "CLEAN(\(slice))", prompt: "Model: test-70b")
        }

        await cleaner.updateFinalizedSegments(["Eh, revisa migraciones."])
        await finishedSignal.wait()
        // Yield once so the actor records wholeCompleted after task.value returns.
        await Task.yield()

        do {
            let resolution = try await cleaner.resolve(
                finalRawTranscript: "Eh, revisa migraciones.",
                canSkipCleanShortTail: { _ in false },
                fallbackClean: { slice in
                    calls.withLock { $0.append("FALLBACK:\(slice)") }
                    return PostProcessingResult(transcript: "FALLBACK(\(slice))", prompt: "Model: test-70b")
                }
            )
            TestSupport.expect(
                resolution.strategy == .speculativeCompletedHit || resolution.strategy == .speculativeInFlightHit,
                "Expected speculative hit, got \(resolution.strategy)"
            )
            TestSupport.expectEqual(resolution.result.transcript, "CLEAN(Eh, revisa migraciones.)")
            let recordedCalls = calls.withLock { $0 }
            TestSupport.expectEqual(recordedCalls, ["Eh, revisa migraciones."])
        } catch {
            TestSupport.expect(false, "Speculative completed hit failed: \(error)")
        }
    }

    private static func testSpeculativeInFlightHit() async {
        let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        let started = AsyncSignal()
        let release = AsyncSignal()
        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 0,
            settledMinWords: 20,
            maxSpeculativeCalls: 4
        ) { slice in
            calls.withLock { $0.append(slice) }
            await started.signal()
            await release.wait()
            return PostProcessingResult(transcript: "CLEAN(\(slice))", prompt: "Model: test-70b")
        }

        await cleaner.updateFinalizedSegments(["Eh, cambia esto."])
        await started.wait()

        let enteredInFlightAwait = AsyncSignal()
        let resolveTask = Task {
            try await cleaner.resolve(
                finalRawTranscript: "Eh, cambia esto.",
                canSkipCleanShortTail: { _ in false },
                fallbackClean: { slice in
                    calls.withLock { $0.append("FALLBACK:\(slice)") }
                    return PostProcessingResult(transcript: "FALLBACK(\(slice))", prompt: "Model: test-70b")
                },
                onAwaitInFlight: { Task { await enteredInFlightAwait.signal() } }
            )
        }
        await enteredInFlightAwait.wait()
        await release.signal()

        do {
            let resolution = try await resolveTask.value
            TestSupport.expectEqual(resolution.strategy, .speculativeInFlightHit)
            TestSupport.expectEqual(resolution.result.transcript, "CLEAN(Eh, cambia esto.)")
            let recordedCalls = calls.withLock { $0 }
            TestSupport.expectEqual(recordedCalls, ["Eh, cambia esto."])
        } catch {
            TestSupport.expect(false, "Speculative in-flight hit failed: \(error)")
        }
    }

    private static func testCancelWhileResolveAwaitsInFlight() async {
        let started = AsyncSignal()
        let cancelledInsideClean = AsyncSignal()
        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 0,
            settledMinWords: 20,
            maxSpeculativeCalls: 4
        ) { slice in
            await started.signal()
            do {
                try await Task.sleep(nanoseconds: 10_000_000_000)
                return PostProcessingResult(transcript: slice, prompt: "Model: test-70b")
            } catch is CancellationError {
                await cancelledInsideClean.signal()
                throw CancellationError()
            }
        }

        await cleaner.updateFinalizedSegments(["Eh, espera un momento."])
        await started.wait()

        let enteredInFlightAwait = AsyncSignal()
        let resolveTask = Task {
            try await cleaner.resolve(
                finalRawTranscript: "Eh, espera un momento.",
                canSkipCleanShortTail: { _ in false },
                fallbackClean: { PostProcessingResult(transcript: $0, prompt: "Model: test-70b") },
                onAwaitInFlight: { Task { await enteredInFlightAwait.signal() } }
            )
        }
        await enteredInFlightAwait.wait()
        await cleaner.cancel()
        await cancelledInsideClean.wait()

        do {
            _ = try await resolveTask.value
            TestSupport.expect(false, "resolve() must throw CancellationError when cancelled concurrently")
        } catch is CancellationError {
            // Expected.
        } catch {
            TestSupport.expect(false, "Unexpected error on concurrent cancel during resolve: \(error)")
        }
    }

    private static func testCancelAbortsFallbackClean() async {
        let fallbackStarted = AsyncSignal()
        let fallbackCancelled = AsyncSignal()
        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 10_000_000_000,
            settledMinWords: 100,
            maxSpeculativeCalls: 2
        ) { slice in
            PostProcessingResult(transcript: slice, prompt: "Model: test-70b")
        }

        let resolveTask = Task {
            try await cleaner.resolve(
                finalRawTranscript: "Eh, frase que va a fallback.",
                canSkipCleanShortTail: { _ in false },
                fallbackClean: { slice in
                    await fallbackStarted.signal()
                    do {
                        try await Task.sleep(nanoseconds: 10_000_000_000)
                        return PostProcessingResult(transcript: slice, prompt: "Model: test-70b")
                    } catch is CancellationError {
                        await fallbackCancelled.signal()
                        throw CancellationError()
                    }
                }
            )
        }

        await fallbackStarted.wait()
        await cleaner.cancel()
        await fallbackCancelled.wait()

        do {
            _ = try await resolveTask.value
            TestSupport.expect(false, "resolve() must throw CancellationError when fallbackClean is cancelled")
        } catch is CancellationError {
            // Expected.
        } catch {
            TestSupport.expect(false, "Unexpected error on fallbackClean cancel: \(error)")
        }
    }

    private static func testResolveAfterCancelThrowsImmediately() async {
        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 0,
            settledMinWords: 20,
            maxSpeculativeCalls: 4
        ) { slice in
            PostProcessingResult(transcript: slice, prompt: "Model: test-70b")
        }
        await cleaner.cancel()
        do {
            _ = try await cleaner.resolve(
                finalRawTranscript: "Hola mundo.",
                canSkipCleanShortTail: { _ in true },
                fallbackClean: { PostProcessingResult(transcript: $0, prompt: "Model: test-70b") }
            )
            TestSupport.expect(false, "resolve() after cancel() must throw CancellationError")
        } catch is CancellationError {
            // Expected.
        } catch {
            TestSupport.expect(false, "Unexpected error on resolve after cancel: \(error)")
        }
    }

    private static func testSettledPrefixWithCleanShortTail() async {
        let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        let prefixStarted = AsyncSignal()
        let longSentence = "Estuve revisando todo el sistema de streaming en vivo de Deepgram y funciona extremadamente rápido en el servidor europeo."
        let tail = "Súbelo a main ahora."

        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 10_000_000_000,
            settledMinWords: 15,
            maxSpeculativeCalls: 4
        ) { slice in
            calls.withLock { $0.append(slice) }
            await prefixStarted.signal()
            return PostProcessingResult(transcript: "CLEAN_PREFIX", prompt: "Model: test-70b")
        }

        await cleaner.updateFinalizedSegments([longSentence, tail])
        await prefixStarted.wait()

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

    private static func testInFlightPrefixNeverDuplicatedWhenResolved() async {
        let prefixStarted = AsyncSignal()
        let releasePrefix = AsyncSignal()
        let longSentence = "Estuve revisando todo el sistema de streaming en vivo de Deepgram y funciona extremadamente rápido en el servidor europeo."
        let tail = "Súbelo a main ahora."

        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 10_000_000_000,
            settledMinWords: 15,
            maxSpeculativeCalls: 4
        ) { _ in
            await prefixStarted.signal()
            await releasePrefix.wait()
            return PostProcessingResult(transcript: "ONCE_ONLY", prompt: "Model: test-70b")
        }

        await cleaner.updateFinalizedSegments([longSentence, tail])
        await prefixStarted.wait()

        let enteredPrefixAwait = AsyncSignal()
        let resolveTask = Task {
            try await cleaner.resolve(
                finalRawTranscript: "\(longSentence) \(tail)",
                canSkipCleanShortTail: { _ in true },
                fallbackClean: { PostProcessingResult(transcript: $0, prompt: "Model: test-70b") },
                onAwaitInFlight: { Task { await enteredPrefixAwait.signal() } }
            )
        }
        await enteredPrefixAwait.wait()
        await releasePrefix.signal()

        do {
            let resolution = try await resolveTask.value
            TestSupport.expectEqual(resolution.strategy, .settledPrefixPlusCleanTail)
            TestSupport.expectEqual(resolution.result.transcript, "ONCE_ONLY \(tail)")
        } catch {
            TestSupport.expect(false, "In-flight prefix single-incorporation test failed: \(error)")
        }
    }

    private static func testSettledPrefixDiscardedOnSelfCorrectionTail() async {
        let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        let prefixStarted = AsyncSignal()
        let longSentence = "Estuve revisando todo el sistema de streaming en vivo de Deepgram y quiero quedar el martes por la tarde."
        let correctionTail = "No, perdón, mejor el jueves."

        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 10_000_000_000,
            settledMinWords: 15,
            maxSpeculativeCalls: 4
        ) { slice in
            calls.withLock { $0.append("SPEC:\(slice)") }
            await prefixStarted.signal()
            return PostProcessingResult(transcript: "PRE_CLEANED", prompt: "Model: test-70b")
        }

        await cleaner.updateFinalizedSegments([longSentence, "Vale."])
        await prefixStarted.wait()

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

    private static func testMultiPrefixExpansionInvalidatedOnSliceSelfCorrection() async {
        let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        let prefix1Done = AsyncSignal()
        let seg1 = "Estuve revisando todo el sistema de streaming en vivo de Deepgram y quedamos el martes por la tarde."
        let seg2 = "No, perdón, mejor el jueves por la mañana para revisar todos los cambios del repositorio con calma."
        let seg3 = "Gracias."

        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 10_000_000_000,
            settledMinWords: 12,
            maxSpeculativeCalls: 4
        ) { slice in
            calls.withLock { $0.append("SPEC:\(slice)") }
            defer { Task { await prefix1Done.signal() } }
            return PostProcessingResult(transcript: "PRE1", prompt: "Model: test-70b")
        }

        // First settle seg1.
        await cleaner.updateFinalizedSegments([seg1, "Seguimos."])
        await prefix1Done.wait()
        await Task.yield()

        // Now seg2 (which corrects seg1!) is followed by a clean seg3: expanding settledPrefix
        // must detect the correction in seg2 and invalidate the prior settledPrefix instead of
        // cleaning seg2 in isolation.
        await cleaner.updateFinalizedSegments([seg1, seg2, seg3])

        let fullRaw = "\(seg1) \(seg2) \(seg3)"
        do {
            let resolution = try await cleaner.resolve(
                finalRawTranscript: fullRaw,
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
                    calls.withLock { $0.append("FULL:\(slice)") }
                    return PostProcessingResult(transcript: "FULL_RECONCILED", prompt: "Model: test-70b")
                }
            )
            TestSupport.expectEqual(resolution.strategy, .fullLLM)
            TestSupport.expectEqual(resolution.result.transcript, "FULL_RECONCILED")
            let recordedCalls = calls.withLock { $0 }
            TestSupport.expect(!recordedCalls.contains("SPEC:\(seg2)"), "Correction slice must never be cleaned in isolation")
            TestSupport.expect(recordedCalls.contains("FULL:\(fullRaw)"), "Full transcript must be reconciled together")
        } catch {
            TestSupport.expect(false, "Multi-prefix slice correction test failed: \(error)")
        }
    }

    private static func testMaxSpeculativeCallsBounded() async {
        let callCount = OSAllocatedUnfairLock<Int>(initialState: 0)
        let firstDone = AsyncSignal()
        let secondDone = AsyncSignal()
        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 0,
            settledMinWords: 100,
            maxSpeculativeCalls: 2
        ) { slice in
            let n = callCount.withLock { count -> Int in
                count += 1
                return count
            }
            if n == 1 { await firstDone.signal() }
            if n == 2 { await secondDone.signal() }
            return PostProcessingResult(transcript: slice, prompt: "Model: test-70b")
        }

        await cleaner.updateFinalizedSegments(["Segmento 1."])
        await firstDone.wait()
        await cleaner.updateFinalizedSegments(["Segmento 1.", "Segmento 2."])
        await secondDone.wait()
        await cleaner.updateFinalizedSegments(["Segmento 1.", "Segmento 2.", "Segmento 3."])
        await Task.yield()

        let total = callCount.withLock { $0 }
        TestSupport.expect(total <= 2, "Speculative calls must stay within maxSpeculativeCalls bound (got \(total))")
        await cleaner.cancel()
    }

    private static func testCancelAbortsBackgroundWork() async {
        let started = AsyncSignal()
        let wasCancelled = AsyncSignal()
        let cleaner = LiveSpeculativeCleaner(
            debounceNanoseconds: 0,
            settledMinWords: 100,
            maxSpeculativeCalls: 2
        ) { slice in
            await started.signal()
            do {
                try await Task.sleep(nanoseconds: 10_000_000_000)
                return PostProcessingResult(transcript: slice, prompt: "Model: test-70b")
            } catch is CancellationError {
                await wasCancelled.signal()
                throw CancellationError()
            }
        }

        await cleaner.updateFinalizedSegments(["Eh, cancela esto."])
        await started.wait()
        await cleaner.cancel()
        await wasCancelled.wait()
    }

    private static func testSessionContextBridgeAttachAndIndividualWaiterCancel() async {
        let bridge = LiveSessionContextBridge()
        let fallbackCtx = AppContext(
            appName: "Fallback", bundleIdentifier: nil, windowTitle: nil, selectedText: nil,
            currentActivity: "", contextSystemPrompt: nil, contextPrompt: nil,
            screenshotDataURL: nil, screenshotMimeType: nil, screenshotError: nil
        )
        let realCtx = AppContext(
            appName: "T3 Code", bundleIdentifier: "com.t3.code", windowTitle: "FreeFlow", selectedText: nil,
            currentActivity: "Editing Swift code", contextSystemPrompt: nil, contextPrompt: nil,
            screenshotDataURL: nil, screenshotMimeType: nil, screenshotError: nil
        )

        // Cancelling one waiter must NOT poison the bridge for subsequent waiters.
        let cancelledWaiter = Task { try await bridge.awaitContext(fallback: { fallbackCtx }) }
        await Task.yield()
        cancelledWaiter.cancel()
        do {
            _ = try await cancelledWaiter.value
            TestSupport.expect(false, "Cancelled waiter should throw CancellationError")
        } catch is CancellationError {
            // Expected.
        } catch {
            TestSupport.expect(false, "Unexpected waiter error: \(error)")
        }

        let liveWaiter = Task { try await bridge.awaitContext(fallback: { fallbackCtx }) }
        await Task.yield()
        let ctxTask = Task<AppContext?, Never> { realCtx }
        await bridge.attach(captured: nil, task: ctxTask)

        do {
            let received = try await liveWaiter.value
            TestSupport.expectEqual(received.appName, "T3 Code")
            TestSupport.expectEqual(received.currentActivity, "Editing Swift code")
        } catch {
            TestSupport.expect(false, "Live waiter after attach failed: \(error)")
        }
    }

    private static func testCloudflareDefaultModelAndDynamicMaxTokens() async {
        let cfModels = ModelConfiguration.llmModels(forBaseURL: "https://api.cloudflare.com/client/v4/accounts/abc/ai/v1")
        TestSupport.expectEqual(cfModels.first, "@cf/meta/llama-3.3-70b-instruct-fp8-fast")

        let captured = OSAllocatedUnfairLock<(model: String?, maxTokens: Int?)>(initialState: (nil, nil))
        let service = PostProcessingService(
            apiKey: "cf-test-key",
            baseURL: "https://api.cloudflare.com/client/v4/accounts/abc/ai/v1",
            preferredModel: "",
            transport: { request in
                if let body = request.httpBody,
                   let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    captured.withLock {
                        $0 = (json["model"] as? String, json["max_tokens"] as? Int)
                    }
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
            let observed = captured.withLock { $0 }
            TestSupport.expectEqual(observed.model, "@cf/meta/llama-3.3-70b-instruct-fp8-fast")
            TestSupport.expectEqual(observed.maxTokens, 400)
        } catch {
            TestSupport.expect(false, "Cloudflare default model + dynamic max_tokens test failed: \(error)")
        }
    }
}
