import Foundation
import UniformTypeIdentifiers

/// What was shared, turned into the title and notes a new task starts with.
struct SharedContent {
    var title = ""
    var notes = ""

    init(page: String, url: String, text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let page = page.trimmingCharacters(in: .whitespacesAndNewlines)
        // The page's name if there is one, or else the first line of the text.
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        title = !page.isEmpty ? page : !first.isEmpty ? String(first.prefix(120)) : URL(string: url)?.host() ?? url
        notes = [text == title ? "" : text, url].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    static func load(from items: [NSExtensionItem]) async -> SharedContent {
        var page = "", url = "", text = ""
        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.propertyList.identifier) {
                    let found = try? await provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier)
                    let results = (found as? NSDictionary)?[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: String]
                    page = results?["title"] ?? page
                    url = results?["url"] ?? url
                    text = results?["selection"] ?? text
                } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let found = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL, !found.isFileURL {
                        url = found.absoluteString
                        // Apps that share a link usually name it here.
                        if page.isEmpty { page = item.attributedContentText?.string ?? item.attributedTitle?.string ?? "" }
                    }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let found = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                        text = found
                    }
                }
            }
        }
        // Some apps send the address as the name too.
        return SharedContent(page: page == url ? "" : page, url: url, text: text == url ? "" : text)
    }
}
