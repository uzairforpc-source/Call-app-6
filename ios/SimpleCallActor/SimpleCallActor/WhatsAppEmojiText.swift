import SwiftUI
import UIKit

/// Detects emoji-only messages and renders WhatsApp-sized HD sprite emojis inline or jumbo
/// while leaving outgoing/incoming SMS wire text as standard Unicode system emojis.
struct WhatsAppEmojiHelper {
    static func emojiOnlyItems(in text: String) -> [String]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var items: [String] = []
        for ch in trimmed {
            if ch.isWhitespace { continue }
            guard isEmojiCharacter(ch) else { return nil }
            items.append(String(ch))
            if items.count > 6 { return nil }
        }
        return items.isEmpty ? nil : items
    }

    static func jumboSize(for count: Int) -> CGFloat {
        switch count {
        case 1: return 56
        case 2: return 44
        case 3: return 36
        default: return 30
        }
    }

    static func isEmojiCharacter(_ ch: Character) -> Bool {
        if let first = ch.unicodeScalars.first, first.properties.isEmojiPresentation {
            return true
        }
        return ch.unicodeScalars.contains { scalar in
            scalar.value == 0xFE0F || scalar.value == 0x200D || scalar.properties.isEmojiPresentation
        }
    }

    static func buildRichText(
        _ source: String,
        searchQuery: String,
        isActiveSearchMatch: Bool,
        inlineEmojiSize: CGFloat = 24
    ) -> Text {
        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let store = NotoEmojiStore.shared

        // If search highlighting is active, preserve exact highlight spans cleanly.
        if !trimmedQuery.isEmpty {
            var attributed = AttributedString(source)
            var searchStart = source.startIndex
            while searchStart < source.endIndex,
                  let stringRange = source.range(
                    of: trimmedQuery,
                    options: [.caseInsensitive, .diacriticInsensitive],
                    range: searchStart..<source.endIndex
                  ) {
                if let attrRange = Range(stringRange, in: attributed) {
                    attributed[attrRange].backgroundColor = isActiveSearchMatch
                        ? Color.yellow.opacity(0.95)
                        : Color.yellow.opacity(0.45)
                    attributed[attrRange].foregroundColor = .black
                }
                searchStart = stringRange.upperBound
            }
            return Text(attributed)
        }

        // Fast path: no emoji characters at all.
        if !source.contains(where: isEmojiCharacter) {
            return Text(source)
        }

        var result = Text("")
        var buffer = ""
        for ch in source {
            if isEmojiCharacter(ch),
               let sprite = store.image(for: String(ch), displayPointSize: inlineEmojiSize) {
                if !buffer.isEmpty {
                    result = result + Text(buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
                result = result + Text(Image(uiImage: sprite)).baselineOffset(-4)
            } else {
                buffer.append(ch)
            }
        }
        if !buffer.isEmpty {
            result = result + Text(buffer)
        }
        return result
    }
}

struct WhatsAppJumboEmojiView: View {
    let emojis: [String]
    @ObservedObject private var store = NotoEmojiStore.shared

    var body: some View {
        let size = WhatsAppEmojiHelper.jumboSize(for: emojis.count)
        HStack(spacing: 4) {
            ForEach(Array(emojis.enumerated()), id: \.offset) { _, ch in
                if let sprite = store.image(for: ch) {
                    Image(uiImage: sprite)
                        .interpolation(.high)
                        .resizable()
                        .scaledToFit()
                        .frame(width: size, height: size)
                } else {
                    Text(ch)
                        .font(.system(size: size * 0.92))
                        .frame(width: size, height: size)
                }
            }
        }
        .onAppear {
            store.prepareIfNeeded()
        }
    }
}
