import Foundation

/// Infer only short, deliberate Tab completions. No browsing history or network lookup.
struct Website {
    let id, name, shortcut, host: String

    private var domain: String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    func owns(_ word: String) -> Bool {
        let label = String(domain.split(separator: ".").first ?? "")
        return [shortcut, name, host, domain, label].contains { $0.lowercased() == word }
    }

    private var suggestions: [String] {
        let words = name.split { !$0.isLetter && !$0.isNumber }
        let letters = words.joined()
        let lower = letters.lowercased()
        guard !lower.isEmpty else { return [] }
        var result = [String(lower.prefix(1)), String(lower.prefix(2))]
        // Match both “YouTube” and “You Tube”, without treating every capital
        // in an acronym as the start of a new word.
        var initials = ""
        for word in words {
            var previous: Character?
            for c in word {
                if previous == nil || (c.isUppercase && previous?.isLowercase == true) {
                    initials.append(c)
                }
                previous = c
            }
        }
        if (2...4).contains(initials.count) { result.append(initials.lowercased()) }
        return result
    }

    /// A native match always stays with Radian. A saved alias wins over an
    /// inference. Never choose between two matches of equal priority.
    static func resolve(_ word: String, sites: [Website], aliases: [String: [String]], infer: Bool) -> Int? {
        guard !word.isEmpty, !sites.contains(where: { $0.owns(word) }) else { return nil }
        let saved = sites.indices.filter { aliases[sites[$0].id]?.contains(word) == true }
        if !saved.isEmpty { return saved.count == 1 ? saved[0] : nil }
        guard infer, word.count <= 4 else { return nil }
        let candidates = sites.indices.filter { sites[$0].suggestions.contains(word) }
        return candidates.count == 1 ? candidates[0] : nil
    }

    func hints(in savedSites: [Website], aliases saved: [String: [String]], draft: [String]? = nil) -> [String] {
        var sites = savedSites, aliases = saved
        if let draft, let index = sites.firstIndex(where: { $0.id == id }) {
            let words = draft.map { $0.lowercased() }
            sites[index] = Website(id: id, name: name, shortcut: words.first ?? "", host: host)
            aliases[id] = Array(words.dropFirst())
        }
        var seen = Set<String>()
        return suggestions.filter { word in
            guard seen.insert(word).inserted, aliases[id]?.contains(word) != true,
                  let index = Self.resolve(word, sites: sites, aliases: aliases, infer: true) else { return false }
            return sites[index].id == id
        }
    }
}
