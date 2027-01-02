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

/// Custom attachment that renders a WhatsApp HD WebP emoji sprite inside UITextView while
/// retaining the exact underlying Unicode emoji string for SMS sending, copy, and cut.
final class WhatsAppEmojiTextAttachment: NSTextAttachment {
    let rawEmoji: String

    init(rawEmoji: String, image: UIImage, font: UIFont) {
        self.rawEmoji = rawEmoji
        super.init(data: nil, ofType: nil)
        self.image = image
        let side = ceil(font.pointSize * 1.18)
        let yOffset = (font.capHeight - side) * 0.5
        self.bounds = CGRect(x: 0, y: yOffset, width: side, height: side)
    }

    required init?(coder: NSCoder) {
        self.rawEmoji = ""
        super.init(coder: coder)
    }
}

/// UITextView subclass that exports raw Unicode emoji text on Copy/Cut and notifies SwiftUI
/// when its fitted height changes (for smooth 1–5 line auto-growth).
final class WhatsAppEmojiUITextView: UITextView {
    var onLayoutWidthChanged: (() -> Void)?
    private var lastLayoutWidth: CGFloat = 0

    override func copy(_ sender: Any?) {
        let range = selectedRange
        if range.length > 0 {
            let sub = attributedText.attributedSubstring(from: range)
            UIPasteboard.general.string = WhatsAppEmojiTextCodec.plainText(from: sub)
        } else {
            super.copy(sender)
        }
    }

    override func cut(_ sender: Any?) {
        let range = selectedRange
        guard range.length > 0 else {
            super.cut(sender)
            return
        }
        let sub = attributedText.attributedSubstring(from: range)
        UIPasteboard.general.string = WhatsAppEmojiTextCodec.plainText(from: sub)
        textStorage.deleteCharacters(in: range)
        selectedRange = NSRange(location: range.location, length: 0)
        delegate?.textViewDidChange?(self)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(bounds.width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = bounds.width
            onLayoutWidthChanged?()
        }
    }
}

enum WhatsAppEmojiTextCodec {
    static func plainText(from attr: NSAttributedString) -> String {
        guard attr.length > 0 else { return "" }
        var out = String()
        out.reserveCapacity(attr.length)
        let fullRange = NSRange(location: 0, length: attr.length)
        let nsString = attr.string as NSString
        attr.enumerateAttribute(.attachment, in: fullRange, options: []) { value, range, _ in
            if let emojiAtt = value as? WhatsAppEmojiTextAttachment {
                out.append(emojiAtt.rawEmoji)
            } else {
                let chunk = nsString.substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
                out.append(chunk)
            }
        }
        return out
    }

    static func attributedString(
        from plain: String,
        font: UIFont,
        textColor: UIColor,
        emojiReady: Bool
    ) -> NSAttributedString {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]
        guard !plain.isEmpty else {
            return NSAttributedString(string: "", attributes: attrs)
        }
        if !emojiReady || !plain.contains(where: WhatsAppEmojiHelper.isEmojiCharacter) {
            return NSAttributedString(string: plain, attributes: attrs)
        }
        let store = NotoEmojiStore.shared
        let emojiPointSize = ceil(font.pointSize * 1.18)
        let result = NSMutableAttributedString()
        var buffer = ""
        for ch in plain {
            let s = String(ch)
            if WhatsAppEmojiHelper.isEmojiCharacter(ch),
               let sprite = store.image(for: s, displayPointSize: emojiPointSize) {
                if !buffer.isEmpty {
                    result.append(NSAttributedString(string: buffer, attributes: attrs))
                    buffer.removeAll(keepingCapacity: true)
                }
                let att = WhatsAppEmojiTextAttachment(rawEmoji: s, image: sprite, font: font)
                result.append(NSAttributedString(attachment: att))
            } else {
                buffer.append(ch)
            }
        }
        if !buffer.isEmpty {
            result.append(NSAttributedString(string: buffer, attributes: attrs))
        }
        return result
    }

    /// Maps a UTF-16 offset inside `attributedText` (where each emoji attachment counts as 1 unit)
    /// into a String.Index inside the equivalent raw Unicode string.
    static func plainIndex(forAttributedOffset utf16Offset: Int, in attr: NSAttributedString, plain: String) -> String.Index {
        let clamped = max(0, min(utf16Offset, attr.length))
        guard clamped > 0 else { return plain.startIndex }
        let prefix = attr.attributedSubstring(from: NSRange(location: 0, length: clamped))
        let plainPrefix = plainText(from: prefix)
        let offset = min(plainPrefix.utf16.count, plain.utf16.count)
        let utf16Idx = plain.utf16.index(plain.utf16.startIndex, offsetBy: offset)
        return String.Index(utf16Idx, within: plain) ?? plain.endIndex
    }

    /// Maps a plain String.Index back into a UTF-16 cursor offset inside an attributed string where
    /// replaced emoji clusters occupy 1 UTF-16 attachment unit.
    static func attributedOffset(forPlainPrefix prefix: String, emojiReady: Bool) -> Int {
        guard !prefix.isEmpty else { return 0 }
        if !emojiReady {
            return prefix.utf16.count
        }
        let store = NotoEmojiStore.shared
        var units = 0
        for ch in prefix {
            let s = String(ch)
            if WhatsAppEmojiHelper.isEmojiCharacter(ch), store.coordinates(for: s) != nil {
                units += 1
            } else {
                units += s.utf16.count
            }
        }
        return units
    }
}

/// Bridge controller allowing the WhatsApp emoji tray to insert/backspace at the live caret
/// and control focus cleanly on the underlying UITextView.
final class WhatsAppEmojiComposerController: ObservableObject {
    fileprivate weak var textView: WhatsAppEmojiUITextView?
    fileprivate var onSyncPlainText: ((String) -> Void)?
    fileprivate var onRefreshHeight: (() -> Void)?
    private let font = UIFont.preferredFont(forTextStyle: .body)

    func focus() {
        DispatchQueue.main.async { [weak self] in
            self?.textView?.becomeFirstResponder()
        }
    }

    func blur() {
        DispatchQueue.main.async { [weak self] in
            self?.textView?.resignFirstResponder()
        }
    }

    func insertEmoji(_ emoji: String) {
        guard let tv = textView else { return }
        let emojiReady = NotoEmojiStore.shared.isReady
        let sel = tv.selectedRange
        let mutable = NSMutableAttributedString(attributedString: tv.attributedText ?? NSAttributedString())
        let insertAttr: NSAttributedString
        if emojiReady,
           let sprite = NotoEmojiStore.shared.image(for: emoji, displayPointSize: ceil(font.pointSize * 1.18)) {
            let att = WhatsAppEmojiTextAttachment(rawEmoji: emoji, image: sprite, font: font)
            insertAttr = NSAttributedString(attachment: att)
        } else {
            insertAttr = NSAttributedString(string: emoji, attributes: [
                .font: font,
                .foregroundColor: UIColor.label
            ])
        }
        let safeLoc = max(0, min(sel.location, mutable.length))
        let safeLen = max(0, min(sel.length, mutable.length - safeLoc))
        mutable.replaceCharacters(in: NSRange(location: safeLoc, length: safeLen), with: insertAttr)
        tv.attributedText = mutable
        tv.typingAttributes = [
            .font: font,
            .foregroundColor: UIColor.label
        ]
        tv.selectedRange = NSRange(location: safeLoc + insertAttr.length, length: 0)
        let plain = WhatsAppEmojiTextCodec.plainText(from: mutable)
        onSyncPlainText?(plain)
        onRefreshHeight?()
        tv.scrollRangeToVisible(tv.selectedRange)
    }

    func deleteBackward() {
        guard let tv = textView else { return }
        let sel = tv.selectedRange
        let mutable = NSMutableAttributedString(attributedString: tv.attributedText ?? NSAttributedString())
        guard mutable.length > 0 else { return }
        if sel.length > 0 {
            let safeLoc = max(0, min(sel.location, mutable.length))
            let safeLen = max(0, min(sel.length, mutable.length - safeLoc))
            mutable.deleteCharacters(in: NSRange(location: safeLoc, length: safeLen))
            tv.attributedText = mutable
            tv.selectedRange = NSRange(location: safeLoc, length: 0)
        } else if sel.location > 0 {
            let safeLoc = min(sel.location, mutable.length)
            // Check if character immediately before caret is a custom emoji attachment (1 UTF-16 unit)
            if safeLoc >= 1,
               tv.attributedText.attribute(.attachment, at: safeLoc - 1, effectiveRange: nil) is WhatsAppEmojiTextAttachment {
                mutable.deleteCharacters(in: NSRange(location: safeLoc - 1, length: 1))
                tv.attributedText = mutable
                tv.selectedRange = NSRange(location: safeLoc - 1, length: 0)
            } else {
                let ns = mutable.string as NSString
                let delRange = ns.rangeOfComposedCharacterSequence(at: safeLoc - 1)
                mutable.deleteCharacters(in: delRange)
                tv.attributedText = mutable
                tv.selectedRange = NSRange(location: delRange.location, length: 0)
            }
        }
        tv.typingAttributes = [
            .font: font,
            .foregroundColor: UIColor.label
        ]
        let plain = WhatsAppEmojiTextCodec.plainText(from: mutable)
        onSyncPlainText?(plain)
        onRefreshHeight?()
    }
}

/// Live auto-growing message composer backed by UITextView that renders new WhatsApp HD WebP
/// emojis inside the input box itself while keeping `$text` as standard Unicode SMS text.
struct WhatsAppEmojiComposerTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var measuredHeight: CGFloat
    let controller: WhatsAppEmojiComposerController
    let placeholder: String
    let emojiReady: Bool
    var maxLines: Int = 5
    var onUserTap: (() -> Void)? = nil

    private static let bodyFont = UIFont.preferredFont(forTextStyle: .body)

    private var minHeight: CGFloat {
        ceil(Self.bodyFont.lineHeight + 8)
    }

    private var maxHeight: CGFloat {
        ceil(Self.bodyFont.lineHeight * CGFloat(maxLines) + 8)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WhatsAppEmojiUITextView {
        let tv = WhatsAppEmojiUITextView()
        tv.delegate = context.coordinator
        tv.backgroundColor = .clear
        tv.font = Self.bodyFont
        tv.textColor = .label
        tv.tintColor = UIColor(red: 0.08, green: 0.50, blue: 0.24, alpha: 1.0)
        tv.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        tv.textContainer.lineFragmentPadding = 0
        tv.isScrollEnabled = false
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.adjustsFontForContentSizeCategory = true
        tv.typingAttributes = [
            .font: Self.bodyFont,
            .foregroundColor: UIColor.label
        ]

        let placeholderLabel = UILabel()
        placeholderLabel.text = placeholder
        placeholderLabel.font = Self.bodyFont
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.tag = 9901
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        tv.addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: tv.leadingAnchor, constant: 1),
            placeholderLabel.topAnchor.constraint(equalTo: tv.topAnchor, constant: 4)
        ])

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap))
        tap.cancelsTouchesInView = false
        tv.addGestureRecognizer(tap)

        tv.onLayoutWidthChanged = { [weak tv, weak coordinator = context.coordinator] in
            guard let tv, let coordinator else { return }
            coordinator.recalculateHeight(for: tv)
        }

        controller.textView = tv
        controller.onSyncPlainText = { [weak coordinator = context.coordinator] plain in
            coordinator?.syncFromController(plain: plain)
        }
        controller.onRefreshHeight = { [weak tv, weak coordinator = context.coordinator] in
            guard let tv, let coordinator else { return }
            coordinator.updatePlaceholder(in: tv, isEmpty: tv.attributedText.length == 0)
            coordinator.recalculateHeight(for: tv)
        }

        context.coordinator.applyAttributed(to: tv, plain: text, emojiReady: emojiReady, preserveCaret: false)
        return tv
    }

    func updateUIView(_ tv: WhatsAppEmojiUITextView, context: Context) {
        context.coordinator.parent = self
        controller.textView = tv

        if let ph = tv.viewWithTag(9901) as? UILabel, ph.text != placeholder {
            ph.text = placeholder
        }

        // Only rewrite attributed text when external text or emoji store readiness changes,
        // and never while an IME composition (markedTextRange) is in progress.
        if tv.markedTextRange == nil {
            let currentPlain = WhatsAppEmojiTextCodec.plainText(from: tv.attributedText ?? NSAttributedString())
            let readyChanged = (context.coordinator.lastEmojiReady != emojiReady)
            if currentPlain != text || readyChanged {
                context.coordinator.applyAttributed(to: tv, plain: text, emojiReady: emojiReady, preserveCaret: readyChanged || currentPlain != text)
            }
        }

        context.coordinator.updatePlaceholder(in: tv, isEmpty: text.isEmpty && tv.attributedText.length == 0)
        context.coordinator.recalculateHeight(for: tv)

        if isFocused && !tv.isFirstResponder {
            DispatchQueue.main.async {
                if !tv.isFirstResponder { tv.becomeFirstResponder() }
            }
        } else if !isFocused && tv.isFirstResponder {
            DispatchQueue.main.async {
                if tv.isFirstResponder { tv.resignFirstResponder() }
            }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: WhatsAppEmojiComposerTextView
        var lastEmojiReady: Bool = false
        private var isUpdatingInternally = false

        init(_ parent: WhatsAppEmojiComposerTextView) {
            self.parent = parent
        }

        @objc func handleTap() {
            parent.onUserTap?()
        }

        func syncFromController(plain: String) {
            guard !isUpdatingInternally else { return }
            if parent.text != plain {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.text = plain
                }
            }
        }

        func updatePlaceholder(in tv: UITextView, isEmpty: Bool) {
            if let ph = tv.viewWithTag(9901) {
                ph.isHidden = !isEmpty
            }
        }

        func recalculateHeight(for tv: UITextView) {
            let width = tv.bounds.width
            guard width > 20 else { return }
            let fitting = tv.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            let minH = parent.minHeight
            let maxH = parent.maxHeight
            let clamped = max(minH, min(maxH, ceil(fitting)))
            let shouldScroll = fitting > maxH + 1
            if tv.isScrollEnabled != shouldScroll {
                tv.isScrollEnabled = shouldScroll
            }
            if abs(parent.measuredHeight - clamped) > 0.5 {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.measuredHeight = clamped
                }
            }
        }

        func applyAttributed(to tv: UITextView, plain: String, emojiReady: Bool, preserveCaret: Bool) {
            isUpdatingInternally = true
            let prevAttr = tv.attributedText ?? NSAttributedString()
            let prevSel = tv.selectedRange
            let prevPrefixCount: Int
            if preserveCaret {
                let prevPlain = WhatsAppEmojiTextCodec.plainText(from: prevAttr)
                let plainCaretIdx = WhatsAppEmojiTextCodec.plainIndex(forAttributedOffset: prevSel.location, in: prevAttr, plain: prevPlain)
                prevPrefixCount = min(prevPlain.utf16.distance(from: prevPlain.utf16.startIndex, to: plainCaretIdx), plain.utf16.count)
            } else {
                prevPrefixCount = plain.utf16.count
            }

            let nextAttr = WhatsAppEmojiTextCodec.attributedString(
                from: plain,
                font: WhatsAppEmojiComposerTextView.bodyFont,
                textColor: .label,
                emojiReady: emojiReady
            )
            tv.attributedText = nextAttr
            tv.typingAttributes = [
                .font: WhatsAppEmojiComposerTextView.bodyFont,
                .foregroundColor: UIColor.label
            ]
            lastEmojiReady = emojiReady

            if preserveCaret {
                let utf16Target = plain.utf16.index(plain.utf16.startIndex, offsetBy: min(prevPrefixCount, plain.utf16.count))
                let targetIdx = String.Index(utf16Target, within: plain) ?? plain.endIndex
                let prefixStr = String(plain[plain.startIndex..<targetIdx])
                let newOffset = WhatsAppEmojiTextCodec.attributedOffset(forPlainPrefix: prefixStr, emojiReady: emojiReady)
                let clampedLoc = max(0, min(newOffset, nextAttr.length))
                tv.selectedRange = NSRange(location: clampedLoc, length: 0)
            } else {
                tv.selectedRange = NSRange(location: nextAttr.length, length: 0)
            }
            updatePlaceholder(in: tv, isEmpty: plain.isEmpty)
            isUpdatingInternally = false
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.isFocused = true
                }
            }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.isFocused = false
                }
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isUpdatingInternally else { return }
            if textView.markedTextRange != nil {
                updatePlaceholder(in: textView, isEmpty: textView.attributedText.length == 0)
                recalculateHeight(for: textView)
                return
            }

            let rawAttr = textView.attributedText ?? NSAttributedString()
            let plain = WhatsAppEmojiTextCodec.plainText(from: rawAttr)

            // If user typed or pasted a new system emoji, immediately swap it for the HD WhatsApp sprite.
            let emojiReady = parent.emojiReady
            if emojiReady && plain.contains(where: WhatsAppEmojiHelper.isEmojiCharacter) {
                let sel = textView.selectedRange
                let prefixPlain = WhatsAppEmojiTextCodec.plainText(
                    from: rawAttr.attributedSubstring(from: NSRange(location: 0, length: max(0, min(sel.location, rawAttr.length))))
                )
                let desiredOffset = WhatsAppEmojiTextCodec.attributedOffset(forPlainPrefix: prefixPlain, emojiReady: true)
                let rebuilt = WhatsAppEmojiTextCodec.attributedString(
                    from: plain,
                    font: WhatsAppEmojiComposerTextView.bodyFont,
                    textColor: .label,
                    emojiReady: true
                )
                if !rebuilt.isEqual(to: rawAttr) {
                    isUpdatingInternally = true
                    textView.attributedText = rebuilt
                    textView.typingAttributes = [
                        .font: WhatsAppEmojiComposerTextView.bodyFont,
                        .foregroundColor: UIColor.label
                    ]
                    let safeLoc = max(0, min(desiredOffset, rebuilt.length))
                    textView.selectedRange = NSRange(location: safeLoc, length: 0)
                    isUpdatingInternally = false
                }
            }

            updatePlaceholder(in: textView, isEmpty: plain.isEmpty)
            recalculateHeight(for: textView)
            if parent.text != plain {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.text = plain
                }
            }
        }
    }
}
