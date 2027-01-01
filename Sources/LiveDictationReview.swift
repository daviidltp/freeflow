import Foundation

/// Adelanta el repaso con IA mientras hablas, para no esperarlo al soltar.
///
/// - El Mac mira cada trozo que da por bueno. Si no hay nada que la IA pueda mejorar, no le pide nada.
/// - Si lo hay, se lo pide ya. Como ese trozo no va a cambiar, la respuesta sirve aunque sigas hablando.
/// - Al soltar vale lo repasado si cubre todo lo dudoso. Si no, se repasa el dictado entero.
///
/// `LiveSpeculativeCleaner` hace algo parecido con las frases de Deepgram, pero las limpia todas:
/// aquí solo se gasta una petición cuando hace falta.
actor LiveDictationReview {
    typealias Reviewed = (text: String, model: String)
    typealias Review = @Sendable (String) async -> Reviewed?

    private struct Request {
        let id: Int
        let text: String
        let task: Task<Reviewed?, Never>
    }

    static let maximumEarlyRequests = 4

    private let needsReview: @Sendable (String) -> Bool
    private let hasRoomForEarlyRequest: @Sendable () -> Bool
    private let review: Review
    private var requests: [Request] = []
    private var launched = 0
    private var isClosed = false

    init(
        needsReview: @escaping @Sendable (String) -> Bool,
        hasRoomForEarlyRequest: @escaping @Sendable () -> Bool = { true },
        review: @escaping Review
    ) {
        self.needsReview = needsReview
        self.hasRoomForEarlyRequest = hasRoomForEarlyRequest
        self.review = review
    }

    /// El principio del dictado que ya no va a cambiar, limpio igual que se limpiará al soltar.
    func update(_ settled: String) {
        guard !isClosed else { return }
        // Una frase a medias se queda para la siguiente.
        let last = Self.lastSentence(of: settled)
        let finished = Self.isFinished(last) ? settled : settled.dropLast(last.count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard needsReview(pendingText(in: finished)) else { return }
        launch(finished)
    }

    /// Texto repasado del dictado completo, o `nil` si vale el del Mac.
    func finish(_ text: String) async -> Reviewed? {
        isClosed = true
        let covering = coveringRequest(of: text)
        let pending = pendingText(in: text)
        for request in requests where request.id != covering?.id { request.task.cancel() }
        guard needsReview(pending) else {
            guard let covering else { return nil }
            return await withTaskCancellationHandler {
                await covering.task.value.map { ($0.text + text.dropFirst(covering.text.count), $0.model) }
            } onCancel: {
                covering.task.cancel()
            }
        }
        covering?.task.cancel()
        return await review(text)
    }

    func cancel() {
        isClosed = true
        requests.forEach { $0.task.cancel() }
        requests = []
    }

    private func launch(_ text: String) {
        guard !isClosed, launched < Self.maximumEarlyRequests, hasRoomForEarlyRequest(),
              !requests.contains(where: { $0.text == text }) else { return }
        launched += 1
        let id = launched
        let task = Task { [review] in await review(text) }
        requests.append(Request(id: id, text: text, task: task))
        // Una petición fallida no cubre nada: al soltar se vuelve a pedir.
        Task {
            if await task.value == nil { self.requests.removeAll { $0.id == id } }
        }
    }

    /// Lo que aún no cubre ninguna petición.
    private func pendingText(in text: String) -> String {
        text.dropFirst(coveringRequest(of: text)?.text.count ?? 0).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// La petición más larga que sigue siendo el principio del dictado, cortada al final de una frase.
    private func coveringRequest(of text: String) -> Request? {
        requests.filter { request in
            guard text.hasPrefix(request.text) else { return false }
            guard let next = text.dropFirst(request.text.count).first else { return true }
            return next.isWhitespace && request.text.last.map { ".?!".contains($0) } == true
        }.max { $0.text.count < $1.text.count }
    }

    /// «Quiero que...» va a seguir; «Opus 5.» puede ser «Opus 5.6».
    private static func isFinished(_ sentence: String) -> Bool {
        sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            .range(of: #"(?<![.\d])[.?!]$"#, options: .regularExpression) != nil
    }

    private static func lastSentence(of text: String) -> String {
        guard let cut = text.range(of: #"(?s)^.*[.?!\n]\s+(?=\S)"#, options: .regularExpression) else { return text }
        return String(text[cut.upperBound...])
    }
}
