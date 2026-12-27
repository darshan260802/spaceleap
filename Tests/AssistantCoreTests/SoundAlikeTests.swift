import Testing
@testable import AssistantCore

@Suite struct SoundAlikeTests {
    private let names = SoundAlike.sites + ["Brave Browser", "Notes", "Reminders", "Calendar", "Photos", "Music", "Mail", "Messages", "Maps", "Safari", "System Settings", "App Store", "Terminal", "TextEdit", "Preview", "Xcode", "Visual Studio Code",
                                            "Slack", "Zoom", "Obsidian", "Warp", "Cursor", "Finder", "Books", "Podcasts", "Weather", "Contacts", "FaceTime", "Shortcuts", "Freeform", "GarageBand", "Passwords", "Voice Memos", "Clock", "Calculator"]

    /// What Apple's recogniser really wrote for these names, said by Indian English voices and by the user.
    @Test(arguments: [("Open get up.", "open GitHub"), ("open Guitub", "open GitHub"), ("Open GTub.", "open GitHub"), ("open Gitam", "open GitHub"), ("Go to geethub.com.", "go to GitHub"), ("Search Jithub for cats", "search GitHub for cats"),
                      ("Search Gitab for space leap", "search GitHub for spaceleap"), ("Open for sale.", "open Vercel"), ("Open Versaire", "open Vercel"), ("open vessel", "open Vercel"), ("Open 0 Dha.", "open Zerodha"), ("open zero da", "open Zerodha"), ("Open Zirodha", "open Zerodha"),
                      ("open get up and create a new repository", "open GitHub and create a new repository"), ("show my repositories on get up", "show my repositories on GitHub"), ("open link din", "open LinkedIn"), ("open you tube", nil), ("open what's app", nil)] as [(String, String?)])
    func misheardNamesArePutRight(_ heard: String, _ meant: String?) { #expect(SoundAlike.corrected(heard, names: names) == meant, "\(heard)") }

    /// Things people really ask for that name no app or site.
    @Test(arguments: ["open settings", "open the first one", "open downloads", "go to models", "open the report", "open my documents", "open a new tab", "open the file menu", "go to the next page", "open pricing", "go to the top", "open preferences",
                      "open history", "open bookmarks", "open the last email", "open billing", "go to issues", "open pull requests", "open the video", "go to profile", "open notifications", "open the guitar page", "go to dashboard", "go to home",
                      "open actions", "open projects", "open products", "go to the store", "open the link", "open cart", "go to orders", "turn the volume down", "I get up at seven", "search for a guitar", "set a reminder on monday", "open recent files", "open notes",
                      "open contact us", "go to checkout", "open the invoice", "open the project", "open teams", "open documentation", "go to support", "open careers", "open the meeting", "open the image", "open description", "open comments", "go to the end"])
    func ordinaryWordsAreLeftAlone(_ request: String) { #expect(SoundAlike.corrected(request, names: names) == nil, "\(request) -> \(SoundAlike.corrected(request, names: names) ?? "")") }
}
