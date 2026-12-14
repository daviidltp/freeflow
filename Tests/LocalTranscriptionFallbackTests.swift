import Foundation

private struct FakeCloudError: LocalizedError {
    var errorDescription: String? { "Rate limit reached (HTTP 429)" }
}

private struct FakeLocalError: LocalizedError {
    var errorDescription: String? { "local failed" }
}

private final class CallCounter: @unchecked Sendable {
    var count = 0
}

enum LocalTranscriptionFallbackTests {
    static func run() async {
        TestSupport.expect(LocalTranscriptionFallback.isAvailable(engine: .cloud, modelDownloaded: true), "cloud with model")
        TestSupport.expect(!LocalTranscriptionFallback.isAvailable(engine: .cloud, modelDownloaded: false), "no model, no download mid-dictation")
        TestSupport.expect(!LocalTranscriptionFallback.isAvailable(engine: .parakeet, modelDownloaded: true), "already local")

        // La nube responde: no se toca Parakeet.
        let localCalls = CallCounter()
        let ok = try? await LocalTranscriptionFallback.transcribe(
            isAvailable: true,
            cloud: { "Hola desde Groq" },
            local: { localCalls.count += 1; return "Hola local" }
        )
        TestSupport.expectEqual(ok, .init(text: "Hola desde Groq", cloudFailure: nil))
        TestSupport.expectEqual(localCalls.count, 0)

        // La nube falla (429): el texto llega igual desde el Mac.
        let rescued = try? await LocalTranscriptionFallback.transcribe(
            isAvailable: true,
            cloud: { throw FakeCloudError() },
            local: { "Hola local" }
        )
        TestSupport.expectEqual(rescued, .init(text: "Hola local", cloudFailure: "Rate limit reached (HTTP 429)"))

        // Sin modelo local: se mantiene el error de la nube.
        do {
            _ = try await LocalTranscriptionFallback.transcribe(
                isAvailable: false,
                cloud: { throw FakeCloudError() },
                local: { "no debería usarse" }
            )
            TestSupport.expect(false, "unavailable fallback should rethrow")
        } catch {
            TestSupport.expect(error is FakeCloudError, "unavailable fallback keeps cloud error")
        }

        // Las dos fallan: se informa del error de la nube.
        do {
            _ = try await LocalTranscriptionFallback.transcribe(
                isAvailable: true,
                cloud: { throw FakeCloudError() },
                local: { throw FakeLocalError() }
            )
            TestSupport.expect(false, "double failure should throw")
        } catch {
            TestSupport.expect(error is FakeCloudError, "double failure reports cloud error")
        }

        // Cancelar el dictado no dispara la transcripción local.
        let cancelledLocal = CallCounter()
        do {
            _ = try await LocalTranscriptionFallback.transcribe(
                isAvailable: true,
                cloud: { throw CancellationError() },
                local: { cancelledLocal.count += 1; return "x" }
            )
            TestSupport.expect(false, "cancellation should throw")
        } catch {
            TestSupport.expect(error is CancellationError, "cancellation propagates")
        }
        TestSupport.expectEqual(cancelledLocal.count, 0)
    }
}
