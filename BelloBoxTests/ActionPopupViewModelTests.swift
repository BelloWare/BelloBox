import XCTest
@testable import BelloBox

@MainActor
final class ActionPopupViewModelTests: XCTestCase {
    func testRetryRepeatsOriginalInstructionAfterPromptIsEdited() async {
        let settings = AppSettings(defaults: temporaryDefaults())
        settings.openAIBaseURL = "https://api.example.com/v1"
        settings.openAIModel = "m-1"
        settings.apiKey = "sk-test"
        let client = clientReturning(status: 500, body: "Temporary error")
        let originalHandler = ActionPopupMockURLProtocol.handler!
        var requests: [Data] = []
        ActionPopupMockURLProtocol.handler = { request in
            if let body = request.httpBody {
                requests.append(body)
            } else if let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
                requests.append(data)
            }
            return try originalHandler(request)
        }
        let viewModel = ActionPopupViewModel(
            selection: TextSelection(text: "Test selection", anchorRect: nil, appName: nil, bundleID: nil, pid: nil),
            settings: settings, client: client, accessibility: AccessibilityService()
        )
        XCTAssertFalse(viewModel.canRetry)
        viewModel.instruction = "Summarize in two words"
        viewModel.runCustom()
        XCTAssertFalse(viewModel.canRetry)
        await waitUntilFinished(viewModel)
        XCTAssertTrue(viewModel.canRetry)
        viewModel.instruction = "A different instruction"
        viewModel.retry()
        await waitUntilFinished(viewModel)
        XCTAssertEqual(requests.count, 2)
        let first = try? JSONSerialization.jsonObject(with: requests.first ?? Data()) as? NSDictionary
        let second = try? JSONSerialization.jsonObject(with: requests.last ?? Data()) as? NSDictionary
        XCTAssertNotNil(first)
        XCTAssertEqual(first, second)
        XCTAssertTrue(viewModel.canRetry)
    }

    func testAnAnswerCanBeWorkedOnAndTheOriginalIsOneClickAway() async {
        let settings = AppSettings(defaults: temporaryDefaults())
        settings.openAIBaseURL = "https://api.example.com/v1"
        settings.openAIModel = "m-1"
        settings.apiKey = "sk-test"
        let client = clientReturning(status: 200, body: "data: {\"choices\":[{\"delta\":{\"content\":\"Better words\"}}]}\n\ndata: [DONE]\n\n")
        let viewModel = ActionPopupViewModel(
            selection: TextSelection(text: "first draft", anchorRect: nil, appName: nil, bundleID: nil, pid: 1),
            settings: settings, client: client, accessibility: AccessibilityService())
        XCTAssertFalse(viewModel.canUseAnswer)
        viewModel.run(QuickAction.library[0])
        await waitUntilFinished(viewModel)
        XCTAssertEqual(viewModel.resultText, "Better words")
        XCTAssertEqual(viewModel.sourceText, "first draft", "Nothing changes until it is asked for")

        viewModel.useAnswer()
        XCTAssertEqual(viewModel.sourceText, "Better words")
        XCTAssertFalse(viewModel.canUseAnswer, "Already in use")
        XCTAssertTrue(viewModel.canReplace)
        XCTAssertEqual(viewModel.selection.text, "first draft", "Replace still goes where the text came from")
        viewModel.retry()
        await waitUntilFinished(viewModel)
        XCTAssertEqual(viewModel.answers.last?.source, "first draft", "Run Again repeats the same request")
        viewModel.run(QuickAction.library[1])
        await waitUntilFinished(viewModel)
        XCTAssertEqual(viewModel.answers.last?.source, "Better words")

        viewModel.useOriginalText()
        viewModel.run(QuickAction.library[1])
        await waitUntilFinished(viewModel)
        XCTAssertEqual(viewModel.answers.last?.source, "first draft")
    }

    func testReplacingKeepsTheSpaceAroundTheSelection() {
        func selection(_ text: String) -> TextSelection { TextSelection(text: text, anchorRect: nil, appName: nil, bundleID: nil, pid: 1) }
        func fitted(_ replacement: String, _ original: String) -> String { selection(original).fitted(replacement) }
        XCTAssertEqual(fitted("Better line.", "Bad line.\n"), "Better line.\n", "The next paragraph stays its own")
        XCTAssertEqual(fitted("word \n", "wrod"), "word", "Nothing is added inside a sentence")
        XCTAssertEqual(fitted("let a = 1\nlet b = 2", "    let a=1\r\n"), "    let a = 1\nlet b = 2\r\n")
        XCTAssertEqual(fitted("One\n\nTwo", "one two"), "One\n\nTwo")
        XCTAssertEqual(fitted("text", "  \n"), "text")
        XCTAssertEqual(fitted("text ", ""), "text ")

        let tools = TextToolsPopupViewModel(selection: selection("{\"a\":1}\n"), settings: AppSettings(defaults: temporaryDefaults()), accessibility: AccessibilityService())
        tools.category = .pretty
        XCTAssertEqual(tools.replacement(for: tools.primaryOutput ?? ""), "{\n  \"a\": 1\n}\n")
        tools.category = .lines
        XCTAssertEqual(tools.replacement(for: "trimmed"), "trimmed", "Other tools change exactly what they show")
    }

    func testRunWithMissingConfigurationClearsStaleStateAndShowsCopyableError() {
        let settings = AppSettings(defaults: temporaryDefaults())
        settings.openAIModel = ""
        let viewModel = ActionPopupViewModel(
            selection: TextSelection(text: "selected text", anchorRect: nil, appName: nil, bundleID: nil, pid: nil),
            settings: settings,
            client: AIClient(),
            accessibility: AccessibilityService()
        )
        viewModel.resultText = "stale output"
        viewModel.isStreaming = true

        viewModel.run(QuickAction.library[0])

        XCTAssertEqual(viewModel.resultText, "")
        XCTAssertFalse(viewModel.isStreaming)
        XCTAssertTrue(viewModel.didRun)
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.copyableText, viewModel.errorMessage)
        XCTAssertFalse(viewModel.canReplace)
        XCTAssertTrue(viewModel.canCopy)
    }

    func testProviderErrorIsShownAfterStreamingTaskFinishes() async {
        let settings = AppSettings(defaults: temporaryDefaults("provider-error"))
        settings.openAIBaseURL = "https://api.example.com/v1"
        settings.openAIModel = "m-1"
        settings.apiKey = "sk-test"
        let client = clientReturning(status: 500, body: #"{"error":{"message":"bad key"}}"#)
        let viewModel = ActionPopupViewModel(
            selection: TextSelection(text: "selected text", anchorRect: nil, appName: nil, bundleID: nil, pid: nil),
            settings: settings,
            client: client,
            accessibility: AccessibilityService()
        )

        viewModel.run(QuickAction.library[0])
        await waitUntilFinished(viewModel)

        XCTAssertFalse(viewModel.isStreaming)
        XCTAssertEqual(viewModel.errorMessage, "The provider is having trouble. Try again in a moment. (HTTP 500) The provider said: bad key")
        XCTAssertEqual(viewModel.copyableText, viewModel.errorMessage)
        XCTAssertTrue(viewModel.canCopy)
        XCTAssertFalse(viewModel.canReplace)
    }

    func testProviderErrorsSayWhatToDo() {
        func text(_ status: Int, _ message: String = "") -> String { AIError.http(status: status, message: message).errorDescription ?? "" }
        XCTAssertEqual(text(401), "The provider didn't accept your API key. (HTTP 401)")
        XCTAssertEqual(text(200, "overloaded"), "The answer stopped early. The provider said: overloaded")
        XCTAssertFalse(text(502, "<html>Bad gateway</html>").contains("<"))
        XCTAssertTrue(text(429).contains("credit"))
        XCTAssertTrue(AIError.http(status: 401, message: "").needsSettings)
        XCTAssertFalse(AIError.http(status: 500, message: "").needsSettings)
        XCTAssertFalse(AIError.transport("offline").needsSettings)
    }

    func testFailedStreamCannotReplaceSelectionWithHiddenPartialText() async {
        let settings = AppSettings(defaults: temporaryDefaults())
        settings.openAIBaseURL = "https://api.example.com/v1"
        settings.openAIModel = "m-1"
        settings.apiKey = "sk-test"
        let body = #"data: {"choices":[{"delta":{"content":"partial output"}}]}"# + "\n\n"
            + #"data: {"error":{"message":"stream failed"}}"# + "\n\n"
        let viewModel = ActionPopupViewModel(
            selection: TextSelection(text: "original", anchorRect: nil, appName: nil, bundleID: nil, pid: nil),
            settings: settings, client: clientReturning(status: 200, body: body), accessibility: AccessibilityService())
        var closeCount = 0
        viewModel.onClose = { closeCount += 1 }
        viewModel.run(QuickAction.library[0])
        await waitUntilFinished(viewModel)
        XCTAssertEqual(viewModel.resultText, "partial output")
        XCTAssertNotNil(viewModel.errorMessage)
        XCTAssertEqual(viewModel.copyableText, "partial output", "The part that arrived is what someone wants to keep")
        XCTAssertFalse(viewModel.copiesError)
        XCTAssertFalse(viewModel.canReplace)
        viewModel.replaceSelection()
        XCTAssertEqual(closeCount, 0)
    }

    func testBlankOrStreamingResponseCannotReplaceSelection() {
        let viewModel = ActionPopupViewModel(
            selection: TextSelection(text: "original", anchorRect: nil, appName: nil, bundleID: nil, pid: nil),
            settings: AppSettings(defaults: temporaryDefaults()), client: AIClient(), accessibility: AccessibilityService())
        var closeCount = 0
        viewModel.onClose = { closeCount += 1 }
        viewModel.resultText = " \n\t"
        XCTAssertFalse(viewModel.canReplace)
        viewModel.replaceSelection()
        viewModel.resultText = "still streaming"
        viewModel.isStreaming = true
        XCTAssertFalse(viewModel.canCopy)
        XCTAssertFalse(viewModel.canReplace)
        viewModel.replaceSelection()
        viewModel.instruction = "new instruction"
        viewModel.runCustom()
        XCTAssertEqual(viewModel.resultText, "still streaming")
        XCTAssertTrue(viewModel.isStreaming)
        XCTAssertEqual(closeCount, 0)
    }

    private func temporaryDefaults(_ name: String = UUID().uuidString) -> UserDefaults {
        let suiteName = "BelloBoxTests.ActionPopupViewModel.\(name)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func waitUntilFinished(_ viewModel: ActionPopupViewModel) async {
        for _ in 0..<50 {
            if !viewModel.isStreaming { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func clientReturning(status: Int, body: String) -> AIClient {
        ActionPopupMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://api.example.com/v1/chat/completions")!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(body.utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ActionPopupMockURLProtocol.self]
        return AIClient(session: URLSession(configuration: configuration))
    }
}

private final class ActionPopupMockURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: AIError.transport("No mock response was configured."))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
