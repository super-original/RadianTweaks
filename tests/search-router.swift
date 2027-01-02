import Foundation

private enum Mode { case search, iCloudTabs }
private enum Kind { case search, url, bookmark, history, openTab, savedTab, completion }
private struct Row { let kind: Kind }
private struct Inputs { let text: String }
private class Model {
    var _presentation = "suggestions"
    var _selection = 0
    var suggestionCache: (inputs: Inputs, value: [Row])? = (Inputs(text: "why?"), [Row(kind: .search)])
    var _mode = Mode.search
    var _siteSearch: String?
    var _text = "why?"
    var _hasExplicitSelection = false
}
private struct Field { var autocomplete: Model? }
private class Coordinator: NSObject { var parent = Field() }

@main struct Tests {
    static func main() throws {
        let suite = "com.radiantweaks.test.\(UUID().uuidString)"
        let settingsStore = UserDefaults(suiteName: suite)!
        defer { settingsStore.removePersistentDomain(forName: suite) }
        precondition(SearchProvider.selected(in: settingsStore) == .chatGPT)
        let encoded = "a%2Bb%20%26%20%23%F0%9F%A6%80"
        var requests = [(String, String)]()
        func request(_ home: String, _ prompt: String) -> String {
            requests.append((home, prompt))
            return "\(home)?rt=test"
        }
        let targets: [SearchProvider: String] = [
            .chatGPT: "https://chatgpt.com/?rt=test",
            .gemini: "https://gemini.google.com/app?rt=test",
            .claude: "https://claude.ai/new?rt=test",
            .perplexity: "https://www.perplexity.ai/search?q=\(encoded)",
        ]
        for provider in SearchProvider.allCases {
            settingsStore.set(provider.rawValue, forKey: "searchProvider")
            let target = Omnibox.replacement("!ai a+b & #🦀", shift: false, option: false, automatic: false, defaults: settingsStore, route: request)
            precondition(target == targets[provider])
            precondition(Omnibox.replacement("why?", shift: false, option: false, automatic: false, defaults: settingsStore, route: request) == nil)
            precondition(Omnibox.replacement("why?", shift: false, option: false, automatic: true, defaults: settingsStore, route: request) == (provider == .perplexity ? provider.address("why?", route: request) : targets[provider]))
        }
        settingsStore.set(SearchProvider.chatGPT.rawValue, forKey: "searchProvider")
        for automatic in [false, true] {
            let manual = Omnibox.replacement("docs", shift: false, option: true, automatic: automatic,
                                             defaults: settingsStore, route: request)
            precondition(manual == targets[.chatGPT])
        }
        precondition(Omnibox.replacement("why?", shift: true, option: false, automatic: true,
                                          defaults: settingsStore, route: request) == "why?")
        precondition(requests.map(\.0) == [
            "https://chatgpt.com/", "https://chatgpt.com/",
            "https://gemini.google.com/app", "https://gemini.google.com/app",
            "https://claude.ai/new", "https://claude.ai/new",
            "https://chatgpt.com/", "https://chatgpt.com/",
        ])
        precondition(requests.map(\.1) == ["a+b & #🦀", "why?", "a+b & #🦀", "why?", "a+b & #🦀", "why?", "docs", "docs"])
        let coordinator = Coordinator(), model = Model()
        precondition(Omnibox.query(coordinator, editorText: "why?") == nil)
        coordinator.parent.autocomplete = model
        precondition(Omnibox.query(coordinator, editorText: "why?") == "why?")
        for (prefix, address) in [("comm", "commonapp.org/"), ("what", "whatsapp.com/"), ("how", "howtogeek.com/")] {
            model._text = prefix
            model.suggestionCache = (Inputs(text: prefix), [Row(kind: .search)])
            precondition(Omnibox.query(coordinator, editorText: address) == nil)
            precondition(Omnibox.query(coordinator, editorText: prefix) == prefix)
        }
        model._text = "why?"
        precondition(Omnibox.query(coordinator, editorText: "why?") == nil) // stale cache
        for kind in [Kind.url, .bookmark, .history, .openTab, .savedTab, .completion] {
            model.suggestionCache = (Inputs(text: "why?"), [Row(kind: kind)])
            precondition(Omnibox.query(coordinator, editorText: "why?") == nil)
        }
        model.suggestionCache = nil
        precondition(Omnibox.query(coordinator, editorText: "why?") == nil)
        model.suggestionCache = (Inputs(text: "why?"), [])
        precondition(Omnibox.query(coordinator, editorText: "why?") == nil)
        model.suggestionCache = (Inputs(text: "why?"), [Row(kind: .search)])
        model._presentation = "shortcuts"
        precondition(Omnibox.query(coordinator, editorText: "why?") == nil)
        model._presentation = "suggestions"
        model._selection = 1
        precondition(Omnibox.query(coordinator, editorText: "why?") == nil)
        model._selection = 0
        model._hasExplicitSelection = true
        precondition(Omnibox.query(coordinator, editorText: "why?") == nil)
        model._hasExplicitSelection = false
        model._siteSearch = "example"
        precondition(Omnibox.query(coordinator, editorText: "why?") == nil)
        model._siteSearch = nil
        model._mode = .iCloudTabs
        precondition(Omnibox.query(coordinator, editorText: "why?") == nil)

        for q in ["what is rust", "weather?", "rust vs swift", "explain monads", "can I use Rust", "why is the sky blue"] {
            precondition(SearchRoute.decide(q) == .unchanged, q)
            precondition(SearchRoute.decide(q, automatic: true) == .ai(q), q)
            precondition(SearchRoute.decide(q, shift: true, automatic: true) == .normal(q))
        }
        for q in ["will smith", "can opener", "vs code download", "explain", "the who", "docs", "can-opener", "whatsapp",
                  "https://example.org/?why", "why.com/test?q=1", "localhost:3000/?x", "file:///why", "who@example.org?",
                  "can", "dose calculator", "why.test", "show", "", "!ai", "!g", "!w what is this"] {
            precondition(SearchRoute.decide(q) == .unchanged, q)
            precondition(SearchRoute.decide(q, automatic: true) == .unchanged, q)
        }
        for address in ["example.com./?why", "localhost.", "my_service:3000", "[::ffff:127.0.0.1]/?q",
                        "[fe80::1%en0]/?why", "3d-printer:80/?x", "javascript: alert('why?')", "../what",
                        "./why", "~alice/how", "example.org\\what", "\u{FEFF}example.org/?why", "!w why"] {
            for automatic in [false, true] {
                precondition(SearchRoute.decide(address, automatic: automatic) == .unchanged, address)
                precondition(SearchRoute.decide(address, option: true, automatic: automatic) == .unchanged, address)
                precondition(SearchRoute.decide(address, shift: true, automatic: automatic) == .unchanged, address)
            }
        }
        precondition(SearchRoute.decide(" !G\twhy? ", automatic: true) == .normal("why?"))
        precondition(SearchRoute.decide("!ai docs") == .ai("docs"))
        precondition(SearchRoute.decide("!ai docs", shift: true) == .normal("docs"))
        precondition(SearchRoute.decide("docs", option: true) == .ai("docs"))
        precondition(SearchRoute.decide("why?", shift: true, option: true) == .normal("why?"))
        precondition(SearchRoute.decide("!g why?") == .unchanged)
        precondition(SearchRoute.decide("why?", shift: true) == .unchanged)
        precondition(SearchRoute.decide(String(repeating: "why ", count: 600) + "?", automatic: true) == .unchanged)

        for query in ["exlpain gravity", "caluclate 20% of 180"] {
            precondition(SearchRoute.decide(query, automatic: true) == .ai(query))
            precondition(SearchRoute.decide(query, automatic: false) == .unchanged)
        }
        precondition(SearchRoute.decide("downlaod python", automatic: true) == .unchanged)

        for q in ["85 lbs in kg", "8 am GMT to PST", "remote design jobs"] {
            precondition(SearchRoute.decide(q, automatic: true) == .unchanged)
            precondition(SearchRoute.decide(q, option: true, automatic: true) == .ai(q))
        }

        // Reject repetitions across splits, including punctuation and case variants.
        var seen = Set<String>()
        func read(_ path: String) throws -> [(String, Bool)] {
            let file = try String(contentsOfFile: path, encoding: .utf8)
            return file.split(separator: "\n").map { line in
                let fields = line.split(separator: "\t")
                precondition(fields.count == 2 && ["ai", "web"].contains(fields[0]), String(line))
                let query = String(fields[1])
                let key = query.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
                precondition(!key.isEmpty && seen.insert(key).inserted, query)
                return (query, fields[0] == "ai")
            }
        }
        _ = try read("scripts/search-intent.tsv")
        _ = try read("scripts/search-context.tsv")
        func evaluate(_ path: String, web: Int, ai: Int, maxFalsePositives: Int, maxMissed: Int) throws {
            let rows = try read(path)
            precondition(rows.count == web + ai && rows.filter { $0.1 }.count == ai)
            var falsePositives = 0, missed = 0
            for (query, expectedAI) in rows {
                let routed = SearchRoute.decide(query, automatic: true) == .ai(query)
                if routed && !expectedAI { falsePositives += 1 }
                if !routed && expectedAI { missed += 1 }
            }
            print("\(path) — \(rows.count - falsePositives - missed)/\(rows.count) correct, \(falsePositives) false positives, \(missed) missed requests")
            precondition(falsePositives <= maxFalsePositives && missed <= maxMissed)
        }
        try evaluate("tests/search-evaluation.tsv", web: 40, ai: 40, maxFalsePositives: 3, maxMissed: 2)
        try evaluate("tests/search-blind.tsv", web: 100, ai: 100, maxFalsePositives: 4, maxMissed: 9)
        try evaluate("tests/search-holdout.tsv", web: 136, ai: 150, maxFalsePositives: 4, maxMissed: 10)
        print("✓ Search routing and omnibox exclusions")
    }
}
