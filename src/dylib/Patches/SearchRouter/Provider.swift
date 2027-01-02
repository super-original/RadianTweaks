import Foundation

enum SearchProvider: String, CaseIterable {
    case chatGPT = "ChatGPT"
    case gemini = "Gemini"
    case claude = "Claude"
    case perplexity = "Perplexity"

    var home: String {
        switch self {
        case .chatGPT: return "https://chatgpt.com/"
        case .gemini: return "https://gemini.google.com/app"
        case .claude: return "https://claude.ai/new"
        case .perplexity: return "https://www.perplexity.ai/"
        }
    }

    func address(_ prompt: String, route: (String, String) -> String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let query = prompt.addingPercentEncoding(withAllowedCharacters: safe)!
        switch self {
        case .chatGPT, .gemini, .claude: return route(home, prompt)
        case .perplexity: return "https://www.perplexity.ai/search?q=\(query)"
        }
    }

    static func selected(in defaults: UserDefaults) -> Self {
        Self(rawValue: defaults.string(forKey: "searchProvider") ?? "") ?? .chatGPT
    }
}
