import SwiftUI
import UIKit

private enum SmsDateFormatterHelper {
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h:mm a"
        return f
    }()

    private static let dayMonthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d/MM"
        return f
    }()

    private static let dayMonthYearFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d/MM/yy"
        return f
    }()

    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEEE"
        return f
    }()

    static func date(from timestamp: Int64) -> Date {
        let seconds = abs(timestamp) > 10_000_000_000 ? Double(timestamp) / 1000.0 : Double(timestamp)
        return Date(timeIntervalSince1970: seconds)
    }

    static func separatorTitle(for timestamp: Int64, now: Date = Date()) -> String {
        let msgDate = date(from: timestamp)
        let cal = Calendar.current
        if cal.isDate(msgDate, inSameDayAs: now) {
            return "Today"
        }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: now),
           cal.isDate(msgDate, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        if let weekAgo = cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: now)),
           msgDate >= weekAgo {
            return weekdayFormatter.string(from: msgDate)
        }
        if cal.component(.year, from: msgDate) == cal.component(.year, from: now) {
            return dayMonthFormatter.string(from: msgDate)
        }
        return dayMonthYearFormatter.string(from: msgDate)
    }

    static func messageTimestamp(for timestamp: Int64, now: Date = Date()) -> String {
        let msgDate = date(from: timestamp)
        let cal = Calendar.current
        let timeStr = timeFormatter.string(from: msgDate)
        if cal.isDate(msgDate, inSameDayAs: now) {
            return timeStr
        }
        if cal.component(.year, from: msgDate) == cal.component(.year, from: now) {
            return "\(dayMonthFormatter.string(from: msgDate)) · \(timeStr)"
        }
        return "\(dayMonthYearFormatter.string(from: msgDate)) · \(timeStr)"
    }
}

private struct WhatsAppSmsBubbleContent: View {
    let bodyText: String
    let parsedReply: ParsedQuotedSms?
    let quoteSenderLabel: String?
    let isIncoming: Bool
    let isFailed: Bool
    let accentColor: Color
    let deepAccentColor: Color
    let searchQuery: String
    let isActiveSearchMatch: Bool
    let onTapQuote: (() -> Void)?
    @ObservedObject private var emojiStore = NotoEmojiStore.shared

    private func highlightedText(_ source: String) -> Text {
        _ = emojiStore.isReady
        return WhatsAppEmojiHelper.buildRichText(
            source,
            searchQuery: searchQuery,
            isActiveSearchMatch: isActiveSearchMatch,
            inlineEmojiSize: 24
        )
    }

    var body: some View {
        let jumboItems = (parsedReply == nil && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ? WhatsAppEmojiHelper.emojiOnlyItems(in: bodyText)
            : nil

        Group {
            if let jumboItems {
                WhatsAppJumboEmojiView(emojis: jumboItems)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    if let parsedReply {
                        Button {
                            onTapQuote?()
                        } label: {
                            HStack(spacing: 0) {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(isIncoming ? deepAccentColor : Color.white.opacity(0.92))
                                    .frame(width: 3.5)
                                VStack(alignment: .leading, spacing: 2) {
                                    if let quoteSenderLabel, !quoteSenderLabel.isEmpty {
                                        Text(quoteSenderLabel)
                                            .font(.caption.weight(.bold))
                                            .foregroundColor(isIncoming ? deepAccentColor : Color.white)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                    Text(parsedReply.quote)
                                        .font(.caption)
                                        .foregroundColor(isIncoming ? .secondary : Color.white.opacity(0.9))
                                        .lineLimit(3)
                                        .truncationMode(.tail)
                                        .multilineTextAlignment(.leading)
                                }
                                .padding(.vertical, 6)
                                .padding(.leading, 8)
                                .padding(.trailing, 10)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .background(isIncoming ? Color.primary.opacity(0.06) : Color.black.opacity(0.18))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(onTapQuote == nil)

                        highlightedText(parsedReply.reply)
                            .font(.body)
                            .foregroundColor(isIncoming ? .primary : .white)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                            .padding(.bottom, 2)
                    } else {
                        highlightedText(bodyText)
                            .font(.body)
                            .foregroundColor(isIncoming ? .primary : .white)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, parsedReply != nil ? 7 : 14)
                .padding(.vertical, parsedReply != nil ? 7 : 9)
                .frame(maxWidth: 280, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    isIncoming
                        ? Color(.secondarySystemBackground)
                        : (isFailed ? Color.red : accentColor)
                )
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .onAppear {
            emojiStore.prepareIfNeeded()
        }
    }
}

struct IosSmsThreadView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var client: ActorClient
    let address: String
    var insideLockedFolder: Bool = false
    @State private var draft = ""
    @State private var recipientInput = ""
    @State private var resolvedAddress: String? = nil
    @State private var messageSimSlot: Int = 0
    @State private var didInitSim: Bool = false
    @State private var copiedMsgId: String? = nil
    @State private var replyingTo: SmsMessageEntry? = nil
    @State private var highlightedMsgId: String? = nil
    @State private var showEmojiTray: Bool = false
    @State private var showInChatSearch: Bool = false
    @State private var inChatSearchText: String = ""
    @State private var currentSearchMatchIndex: Int = 0
    @State private var pendingScrollTargetId: String? = nil
    @State private var pendingScrollAnchor: UnitPoint = .top
    @State private var showCallConfirm: Bool = false
    @StateObject private var keyboardObserver = KeyboardHeightObserver()
    @FocusState private var composerFocused: Bool
    @FocusState private var inChatSearchFocused: Bool

    private var isNewCompose: Bool {
        address == "__NEW__" && resolvedAddress == nil
    }

    private var activeAddress: String {
        if let resolvedAddress, !resolvedAddress.isEmpty { return resolvedAddress }
        return address == "__NEW__" ? recipientInput : address
    }

    private var isDialable: Bool {
        isDialableAddress(activeAddress)
    }

    private var callDisplayName: String {
        if let name = client.contactName(for: activeAddress), !name.isEmpty {
            return name
        }
        return activeAddress
    }

    private var threadMessages: [SmsMessageEntry] {
        if isNewCompose { return [] }
        let key = ActorClient.threadMatchKey(activeAddress)
        if let cached = client.threadsByKey[key] {
            return cached
        }
        return client.smsMessages
            .filter { ActorClient.threadMatchKey($0.address) == key }
            .sorted(by: ActorClient.smsOrderLess)
    }

    private var searchMatchIds: [String] {
        let trimmed = inChatSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard showInChatSearch, !trimmed.isEmpty else { return [] }
        return threadMessages.compactMap { msg in
            let parsed = client.parsedQuotesById[msg.id]
            let target = parsed?.reply ?? msg.body
            if target.localizedCaseInsensitiveContains(trimmed) || msg.body.localizedCaseInsensitiveContains(trimmed) {
                return msg.id
            }
            return nil
        }
    }

    private var activeSearchMatchId: String? {
        let matches = searchMatchIds
        guard !matches.isEmpty else { return nil }
        let clamped = max(0, min(currentSearchMatchIndex, matches.count - 1))
        return matches[clamped]
    }

    private var recipientSuggestions: [ContactEntry] {
        let q = recipientInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let pool = client.contacts
        if q.isEmpty { return Array(pool.prefix(12)) }
        return pool.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.phone.localizedCaseInsensitiveContains(q)
        }.prefix(12).map { $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            if isNewCompose {
                HStack(spacing: 8) {
                    Text("To:")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.secondary)
                    TextField("Name or phone number", text: $recipientInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemBackground))
                Divider()
            }

            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    if !isNewCompose && showInChatSearch {
                        let matches = searchMatchIds
                        let hasQuery = !inChatSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        HStack(spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.secondary)
                                TextField("Search messages", text: $inChatSearchText)
                                    .font(.subheadline)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled(true)
                                    .focused($inChatSearchFocused)
                                    .submitLabel(.search)
                                    .onSubmit {
                                        if !matches.isEmpty {
                                            pendingScrollAnchor = .center
                                            pendingScrollTargetId = matches[max(0, min(currentSearchMatchIndex, matches.count - 1))]
                                        }
                                    }
                                if hasQuery {
                                    Text(matches.isEmpty ? "0" : "\(currentSearchMatchIndex + 1)/\(matches.count)")
                                        .font(.caption2.monospacedDigit().weight(.semibold))
                                        .foregroundColor(matches.isEmpty ? .red : .secondary)
                                    Button {
                                        inChatSearchText = ""
                                        currentSearchMatchIndex = 0
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color(.tertiarySystemBackground))
                            .cornerRadius(10)

                            Button {
                                guard !matches.isEmpty else { return }
                                CallHaptics.controlTap()
                                currentSearchMatchIndex = (currentSearchMatchIndex - 1 + matches.count) % matches.count
                                pendingScrollAnchor = .center
                                pendingScrollTargetId = matches[currentSearchMatchIndex]
                            } label: {
                                Image(systemName: "chevron.up")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(width: 28, height: 30)
                                    .contentShape(Rectangle())
                            }
                            .disabled(matches.isEmpty)

                            Button {
                                guard !matches.isEmpty else { return }
                                CallHaptics.controlTap()
                                currentSearchMatchIndex = (currentSearchMatchIndex + 1) % matches.count
                                pendingScrollAnchor = .center
                                pendingScrollTargetId = matches[currentSearchMatchIndex]
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(width: 28, height: 30)
                                    .contentShape(Rectangle())
                            }
                            .disabled(matches.isEmpty)

                            Button("Done") {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    showInChatSearch = false
                                }
                                inChatSearchText = ""
                                currentSearchMatchIndex = 0
                                inChatSearchFocused = false
                            }
                            .font(.subheadline.weight(.medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(.secondarySystemBackground))
                        Divider()
                    }

                    if !isNewCompose,
                       let pinnedId = client.pinnedMessageId(for: activeAddress),
                       let pinnedMsg = threadMessages.first(where: { $0.id == pinnedId }) {
                        HStack(spacing: 10) {
                            Image(systemName: "pin.fill")
                                .font(.caption.bold())
                                .foregroundColor(client.appAccentTheme.deepColor)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Pinned Message")
                                    .font(.caption2.bold())
                                    .foregroundColor(client.appAccentTheme.deepColor)
                                Text(client.cachedPlainPreview(for: pinnedMsg))
                                    .font(.caption)
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.easeOut(duration: 0.25)) {
                                    proxy.scrollTo(pinnedId, anchor: .center)
                                }
                            }
                            Button {
                                client.togglePinMessage(id: pinnedId, address: activeAddress)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.bold())
                                    .foregroundColor(.secondary)
                                    .padding(6)
                            }
                            .accessibilityLabel("Unpin message")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(client.appAccentTheme.color.opacity(0.10))
                        Divider()
                    }

                    ScrollView {
                    LazyVStack(spacing: 8) {
                        if isNewCompose && !recipientSuggestions.isEmpty && recipientInput.trimmingCharacters(in: .whitespaces).count < 11 {
                            ForEach(recipientSuggestions) { entry in
                                Button {
                                    recipientInput = entry.phone
                                    resolvedAddress = entry.phone
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.name)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundColor(.primary)
                                            Text(entry.phone)
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                        Spacer()
                                    }
                                    .padding(.vertical, 6)
                                }
                                .buttonStyle(.plain)
                                Divider()
                            }
                        }

                        ForEach(Array(threadMessages.enumerated()), id: \.element.id) { index, msg in
                            let isFailed = msg.status == "failed"
                            let isSending = msg.status == "sending"
                            let isDelivered = msg.status == "delivered"
                            let otpCode = msg.direction != "out" ? OtpExtractor.extractCode(from: msg.body, sender: msg.address) : nil
                            let isIncoming = msg.direction != "out"
                            let isMsgPinned = !isNewCompose && client.pinnedMessageId(for: activeAddress) == msg.id
                            let msgDate = SmsDateFormatterHelper.date(from: msg.timestamp)
                            let prevDate = index > 0 ? SmsDateFormatterHelper.date(from: threadMessages[index - 1].timestamp) : nil
                            let showDayHeader = prevDate.map { !Calendar.current.isDate(msgDate, inSameDayAs: $0) } ?? true
                            let timeLabel = SmsDateFormatterHelper.messageTimestamp(for: msg.timestamp)

                            if showDayHeader {
                                HStack {
                                    Spacer(minLength: 0)
                                    Text(SmsDateFormatterHelper.separatorTitle(for: msg.timestamp))
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.secondary)
                                        .padding(.vertical, 6)
                                    Spacer(minLength: 0)
                                }
                            }

                            SwipeToReplySmsRow(
                                enabled: true,
                                onSwipeReply: {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        replyingTo = msg
                                    }
                                    if !showEmojiTray {
                                        composerFocused = true
                                    }
                                }
                            ) {
                                HStack {
                                    if !isIncoming { Spacer(minLength: 48) }
                                    VStack(alignment: isIncoming ? .leading : .trailing, spacing: 4) {
                                        let parsedReply = client.parsedQuotesById[msg.id]
                                        let quotedOrigin = client.quotedOriginById[msg.id]
                                        let quoteSenderLabel: String? = parsedReply.map { _ in
                                            guard let origin = quotedOrigin else { return "Quoted message" }
                                            return origin.direction == "out"
                                                ? "You"
                                                : (client.contactName(for: activeAddress) ?? activeAddress)
                                        }
                                        let activeMatchId = activeSearchMatchId
                                        WhatsAppSmsBubbleContent(
                                            bodyText: msg.body,
                                            parsedReply: parsedReply,
                                            quoteSenderLabel: quoteSenderLabel,
                                            isIncoming: isIncoming,
                                            isFailed: isFailed,
                                            accentColor: client.appAccentTheme.color,
                                            deepAccentColor: client.appAccentTheme.deepColor,
                                            searchQuery: showInChatSearch ? inChatSearchText : "",
                                            isActiveSearchMatch: activeMatchId == msg.id,
                                            onTapQuote: quotedOrigin.map { origin in
                                                {
                                                    CallHaptics.controlTap()
                                                    withAnimation(.easeOut(duration: 0.25)) {
                                                        proxy.scrollTo(origin.id, anchor: .center)
                                                        highlightedMsgId = origin.id
                                                    }
                                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                                        if highlightedMsgId == origin.id {
                                                            withAnimation(.easeOut(duration: 0.25)) {
                                                                highlightedMsgId = nil
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        )
                                            .contextMenu {
                                                Button {
                                                    CallHaptics.controlTap()
                                                    withAnimation(.easeOut(duration: 0.18)) {
                                                        replyingTo = msg
                                                    }
                                                    if !showEmojiTray {
                                                        composerFocused = true
                                                    }
                                                } label: {
                                                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                                                }
                                                if !isNewCompose {
                                                    Button {
                                                        client.togglePinMessage(id: msg.id, address: activeAddress)
                                                    } label: {
                                                        Label(isMsgPinned ? "Unpin Message" : "Pin Message", systemImage: isMsgPinned ? "pin.slash" : "pin")
                                                    }
                                                }
                                                Button(role: .destructive) {
                                                    client.deleteSms(msg)
                                                } label: {
                                                    Label("Delete Message", systemImage: "trash")
                                                }
                                            }

                                        if let code = otpCode {
                                            Button {
                                                client.copyOtp(code)
                                                copiedMsgId = msg.id
                                                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                                    if copiedMsgId == msg.id { copiedMsgId = nil }
                                                }
                                            } label: {
                                                HStack(spacing: 5) {
                                                    Image(systemName: copiedMsgId == msg.id ? "checkmark.circle.fill" : "doc.on.doc")
                                                        .font(.caption2.bold())
                                                    Text(copiedMsgId == msg.id ? "Copied \(code)" : "Copy Code: \(code)")
                                                        .font(.caption.monospacedDigit().weight(.semibold))
                                                }
                                                .foregroundColor(client.appAccentTheme.deepColor)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 5)
                                                .background(client.appAccentTheme.color.opacity(0.14))
                                                .cornerRadius(12)
                                            }
                                            .buttonStyle(.plain)
                                        }

                                        HStack(spacing: 5) {
                                            if isMsgPinned {
                                                Image(systemName: "pin.fill")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundColor(client.appAccentTheme.deepColor)
                                            }
                                            if isFailed {
                                                Text("\(msg.error ?? "Not Delivered") · \(timeLabel)")
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundColor(.red)
                                                Button("Retry") {
                                                    client.retrySms(msg)
                                                }
                                                .font(.caption2.bold())
                                                .foregroundColor(.red)
                                            } else {
                                                let label = isIncoming
                                                    ? "Received"
                                                    : (isSending ? "Sending..." : (isDelivered ? "Delivered ✓✓" : "Sent ✓"))
                                                Text("\(label) · \(timeLabel) · SIM \(msg.simSlot + 1)")
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundColor(isDelivered ? client.appAccentTheme.deepColor : .secondary)
                                            }
                                        }
                                    }
                                    if isIncoming { Spacer(minLength: 48) }
                                }
                                .padding(.vertical, 3)
                                .padding(.horizontal, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(client.appAccentTheme.color.opacity(highlightedMsgId == msg.id ? 0.22 : 0))
                                )
                                .animation(.easeOut(duration: 0.35), value: highlightedMsgId == msg.id)
                            }
                            .id(msg.id)
                        }
                    }
                    .padding(14)
                    .background(DisableScrollToTop())
                }
                .onAppear {
                    NotoEmojiStore.shared.prepareIfNeeded()
                    if !didInitSim {
                        messageSimSlot = client.selectedSimSlot
                        didInitSim = true
                    }
                    if !isNewCompose {
                        client.activeThreadKey = ActorClient.threadMatchKey(activeAddress)
                        client.markThreadRead(address: activeAddress)
                    }
                    if let last = threadMessages.last {
                        DispatchQueue.main.async {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
                .onDisappear {
                    replyingTo = nil
                    showEmojiTray = false
                    showInChatSearch = false
                    inChatSearchText = ""
                    currentSearchMatchIndex = 0
                    inChatSearchFocused = false
                    showCallConfirm = false
                    let resolved = ActorClient.threadMatchKey(activeAddress)
                    if client.activeThreadKey == resolved {
                        client.activeThreadKey = nil
                    }
                }
                .onChange(of: threadMessages.count) { _ in
                    if !isNewCompose && client.activeThreadKey == ActorClient.threadMatchKey(activeAddress) {
                        client.markThreadRead(address: activeAddress)
                    }
                    if let last = threadMessages.last {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: showEmojiTray) { opened in
                    if opened, let last = threadMessages.last {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }
                }
                .onChange(of: composerFocused) { focused in
                    if focused && showEmojiTray {
                        showEmojiTray = false
                    }
                }
                .onChange(of: pendingScrollTargetId) { targetId in
                    guard let targetId else { return }
                    pendingScrollTargetId = nil
                    withAnimation(.easeOut(duration: 0.28)) {
                        proxy.scrollTo(targetId, anchor: pendingScrollAnchor)
                        highlightedMsgId = targetId
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        if highlightedMsgId == targetId {
                            withAnimation(.easeOut(duration: 0.25)) {
                                highlightedMsgId = nil
                            }
                        }
                    }
                }
                .onChange(of: inChatSearchText) { _ in
                    let matches = searchMatchIds
                    if let lastIndex = matches.indices.last {
                        currentSearchMatchIndex = lastIndex
                        withAnimation(.easeOut(duration: 0.22)) {
                            proxy.scrollTo(matches[lastIndex], anchor: .center)
                        }
                    } else {
                        currentSearchMatchIndex = 0
                    }
                }
                }
            }

            Divider()

            if let replyMsg = replyingTo {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(red: 0.20, green: 0.78, blue: 0.35))
                        .frame(width: 4, height: 38)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(replyMsg.direction == "out" ? "You" : (client.contactName(for: replyMsg.address) ?? replyMsg.address))
                            .font(.caption.bold())
                            .foregroundColor(Color(red: 0.08, green: 0.50, blue: 0.24))
                            .lineLimit(1)
                        Text(client.cachedPlainPreview(for: replyMsg))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        CallHaptics.controlTap()
                        withAnimation(.easeOut(duration: 0.16)) {
                            replyingTo = nil
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundColor(Color(.systemGray3))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cancel reply")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(12)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 2)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Button {
                        CallHaptics.controlTap()
                        if showEmojiTray {
                            showEmojiTray = false
                            composerFocused = true
                        } else {
                            composerFocused = false
                            showEmojiTray = true
                        }
                    } label: {
                        Image(systemName: showEmojiTray ? "keyboard" : "face.smiling")
                            .font(.system(size: 21, weight: .regular))
                            .foregroundColor(showEmojiTray ? Color(red: 0.08, green: 0.50, blue: 0.24) : .secondary)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showEmojiTray ? "Show keyboard" : "Show emojis")

                    TextField("Message", text: $draft, axis: .vertical)
                        .lineLimit(1...5)
                        .focused($composerFocused)
                        .simultaneousGesture(
                            TapGesture().onEnded {
                                if showEmojiTray {
                                    showEmojiTray = false
                                    composerFocused = true
                                }
                            }
                        )

                    // In-chat SIM selector inside the right side of the text box before Send
                    Menu {
                        ForEach(client.simSlots) { sim in
                            Button {
                                messageSimSlot = sim.slotIndex
                            } label: {
                                Label("\(sim.label) · \(sim.carrier)", systemImage: messageSimSlot == sim.slotIndex ? "checkmark" : "simcard")
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "simcard.fill")
                                .font(.system(size: 12, weight: .semibold))
                            Text("SIM \(messageSimSlot + 1)")
                                .font(.caption2.bold())
                        }
                        .foregroundColor(Color(red: 0.08, green: 0.50, blue: 0.24))
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(Color(red: 0.20, green: 0.78, blue: 0.35).opacity(0.16))
                        .clipShape(Capsule())
                    }
                    .accessibilityLabel("Select SIM card for message")
                }
                .padding(.leading, 10)
                .padding(.trailing, 8)
                .padding(.vertical, 7)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(20)

                Button {
                    let cleaned = EmergencyGuard.sanitizeSmsRecipient(activeAddress)
                    let trimmedDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleaned.isEmpty, !trimmedDraft.isEmpty else { return }
                    let body: String
                    if let replyMsg = replyingTo {
                        body = SmsReplyFormatter.formatQuotedSmsBody(
                            quotedText: replyMsg.body,
                            replyText: trimmedDraft
                        )
                    } else {
                        body = draft
                    }
                    draft = ""
                    replyingTo = nil
                    if resolvedAddress == nil && address == "__NEW__" {
                        resolvedAddress = cleaned
                    }
                    client.sendSms(to: cleaned, body: body, simSlot: messageSimSlot)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                        .foregroundColor(Color(red: 0.20, green: 0.78, blue: 0.35))
                }
                .disabled(EmergencyGuard.sanitizeSmsRecipient(activeAddress).isEmpty || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.systemBackground))

            if showEmojiTray {
                WhatsAppAndroidEmojiTray(
                    trayHeight: keyboardObserver.trayContentHeight,
                    onInsertEmoji: { emoji in
                        draft.append(emoji)
                    },
                    onBackspace: {
                        if !draft.isEmpty {
                            draft.removeLast()
                        }
                    }
                )
            }
        }
        .navigationTitle(isNewCompose ? "New Message" : (client.contactName(for: activeAddress) ?? activeAddress))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .background(DisableInteractivePopGesture())
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    dismiss()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.semibold))
                        Text("Messages")
                    }
                }
            }
            if !isNewCompose {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if isDialable {
                        Button {
                            CallHaptics.controlTap()
                            showCallConfirm = true
                        } label: {
                            Image(systemName: "phone.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(width: 30, height: 34)
                                .contentShape(Rectangle())
                        }
                        .disabled(!client.canPlaceCalls)
                        .accessibilityLabel("Call \(callDisplayName)")
                    }
                    Button {
                        CallHaptics.controlTap()
                        withAnimation(.easeOut(duration: 0.18)) {
                            showInChatSearch.toggle()
                        }
                        if showInChatSearch {
                            composerFocused = false
                            showEmojiTray = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                                inChatSearchFocused = true
                            }
                        } else {
                            inChatSearchText = ""
                            currentSearchMatchIndex = 0
                            inChatSearchFocused = false
                        }
                    } label: {
                        Image(systemName: showInChatSearch ? "magnifyingglass.circle.fill" : "magnifyingglass")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 30, height: 34)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Search in chat")
                    Menu {
                        if let first = threadMessages.first {
                            Button {
                                CallHaptics.controlTap()
                                pendingScrollAnchor = .top
                                pendingScrollTargetId = first.id
                            } label: {
                                Label("Go to First Message", systemImage: "arrow.up.to.line")
                            }
                            Divider()
                        }
                        let pinned = client.isThreadPinned(address: activeAddress)
                        let locked = client.isThreadLocked(address: activeAddress)
                        Button {
                            client.togglePinThread(address: activeAddress)
                        } label: {
                            Label(pinned ? "Unpin Chat" : "Pin Chat", systemImage: pinned ? "pin.slash" : "pin")
                        }
                        Button {
                            let nowLocked = client.toggleLockThread(address: activeAddress)
                            if nowLocked && !insideLockedFolder {
                                dismiss()
                            } else if !nowLocked && insideLockedFolder {
                                dismiss()
                            }
                        } label: {
                            Label(locked ? "Unlock Chat" : "Lock Chat", systemImage: locked ? "lock.open" : "lock")
                        }
                        let blocked = client.isBlocked(activeAddress)
                        Button(role: blocked ? nil : .destructive) {
                            if blocked {
                                client.unblockNumber(activeAddress)
                            } else {
                                client.blockNumber(activeAddress)
                            }
                        } label: {
                            Label(blocked ? "Unblock Sender" : "Block Spam Sender", systemImage: blocked ? "checkmark.shield" : "hand.raised.fill")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 30, height: 34)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Chat options")
                }
            }
        }
        .alert("Call \(callDisplayName)?", isPresented: $showCallConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Call") {
                client.placeCall(activeAddress)
            }
        } message: {
            if let name = client.contactName(for: activeAddress), !name.isEmpty {
                Text(activeAddress)
            } else {
                Text("Place a call using your Actual phone?")
            }
        }
    }
}

private struct DisableInteractivePopGesture: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller {
        Controller()
    }

    func updateUIViewController(_ uiViewController: Controller, context: Context) {
        uiViewController.disableSwipeBack()
    }

    final class Controller: UIViewController {
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            disableSwipeBack()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            disableSwipeBack()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            navigationController?.interactivePopGestureRecognizer?.isEnabled = true
        }

        func disableSwipeBack() {
            navigationController?.interactivePopGestureRecognizer?.isEnabled = false
        }
    }
}

/// WhatsApp-style right-swipe row for incoming SMS messages.
/// Only engages on clearly horizontal right drags so vertical scrolling remains smooth.
private struct SwipeToReplySmsRow<Content: View>: View {
    let enabled: Bool
    let onSwipeReply: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var dragOffset: CGFloat = 0
    @State private var didTriggerHaptic: Bool = false

    private let triggerThreshold: CGFloat = 54
    private let maxDrag: CGFloat = 76

    var body: some View {
        ZStack(alignment: .leading) {
            if enabled && dragOffset > 8 {
                let progress = min(1.0, dragOffset / triggerThreshold)
                ZStack {
                    Circle()
                        .fill(progress >= 1.0 ? Color(red: 0.20, green: 0.78, blue: 0.35) : Color(.secondarySystemBackground))
                        .frame(width: 30, height: 30)
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(progress >= 1.0 ? .white : .secondary)
                }
                .scaleEffect(0.65 + 0.35 * progress)
                .opacity(Double(progress))
                .padding(.leading, 4)
            }

            content()
                .offset(x: enabled ? dragOffset : 0)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 24, coordinateSpace: .local)
                .onChanged { value in
                    guard enabled else { return }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    // Strictly ignore vertical/diagonal scrolls and left swipes
                    guard dx > 0, dx > abs(dy) * 2.0 else {
                        if dragOffset > 0 && abs(dy) > abs(dx) {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.8)) {
                                dragOffset = 0
                            }
                            didTriggerHaptic = false
                        }
                        return
                    }
                    let resisted: CGFloat
                    if dx <= triggerThreshold {
                        resisted = dx
                    } else {
                        resisted = triggerThreshold + (dx - triggerThreshold) * 0.28
                    }
                    dragOffset = min(maxDrag, resisted)
                    if dragOffset >= triggerThreshold && !didTriggerHaptic {
                        didTriggerHaptic = true
                        CallHaptics.controlTap()
                    }
                }
                .onEnded { value in
                    guard enabled else { return }
                    let shouldReply = dragOffset >= triggerThreshold - 2 && value.translation.width > 0
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.78)) {
                        dragOffset = 0
                    }
                    didTriggerHaptic = false
                    if shouldReply {
                        onSwipeReply()
                    }
                }
        )
    }
}
