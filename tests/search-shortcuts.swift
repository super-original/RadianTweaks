import Foundation

@main enum ShortcutTests {
    static func main() {
        let video = Website(id: "video", name: "YouTube", shortcut: "youtube", host: "www.youtube.com")
        let mail = Website(id: "mail", name: "Fast Mail", shortcut: "inbox", host: "www.fastmail.com")
        let yoga = Website(id: "yoga", name: "Yoga", shortcut: "mat", host: "yoga.example")
        let sites = [video, mail]
        let aliases = ["mail": ["yo", "work"], "deleted": ["yt"]]
        func lookup(_ input: String, _ websites: [Website] = sites, saved: [String: [String]] = [:], tab: Bool = true) -> Int? {
            Website.resolve(input.lowercased(), sites: websites, aliases: saved, infer: tab)
        }

        for word in ["Y", "yo", "yt"] {
            precondition(lookup(word) == 0)
            precondition(lookup(word, tab: false) == nil)
        }
        precondition(lookup("fm") == 1)
        precondition(lookup("yo", sites + [yoga]) == nil)
        precondition(lookup("y", sites + [yoga]) == nil)
        precondition(lookup("yo", saved: aliases) == 1)
        precondition(lookup("work", saved: aliases, tab: false) == 1)
        precondition(lookup("yt", saved: aliases) == 0)
        precondition(lookup("u", saved: ["mail": ["u"], "video": ["u"]]) == nil)
        for word in ["", "u", "you", "hello world", "x", "inbox", "fastmail", "youtube", "youtube.com"] {
            precondition(lookup(word) == nil)
        }
        precondition(lookup("inbox", saved: ["video": ["inbox"]]) == nil)
        precondition(video.hints(in: sites, aliases: aliases) == ["y", "yt"])
        precondition(video.hints(in: sites, aliases: [:], draft: ["youtube", "YT"]) == ["y", "yo"])
        precondition(video.hints(in: sites, aliases: ["video": ["yt"]], draft: ["youtube"]) == ["y", "yo", "yt"])
        precondition(video.hints(in: sites, aliases: aliases, draft: ["y"]) == ["yt"])
        print("✓ unique Tab shortcuts, explicit overrides, conflicts and ordinary input")
    }
}
