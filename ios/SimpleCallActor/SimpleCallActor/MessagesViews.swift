import SwiftUI
import UIKit

func isDialableAddress(_ raw: String) -> Bool {
    raw.filter(\.isNumber).count >= 3 && !raw.contains(where: { $0.isLetter })
}

private struct SmsThread: Identifiable {
    let id: String
    let address: String
    let latest: SmsMessageEntry
}

/// Compact WhatsApp-style speech-bubble + padlock icon with a smooth lock-settle animation.
private struct AnimatedLockedChatIcon: View {
    let color: Color
    let trigger: Int

    @State private var shackleLift: CGFloat = 0
    @State private var tiltDegrees: Double = 0
    @State private var iconScale: CGFloat = 1.0

    var body: some View {
        ZStack {
            // Padlock shackle arch above the speech bubble
            LockShackleShape()
                .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                .frame(width: 9.0, height: 6.5)
                .offset(y: -7.9 + shackleLift)

            // Speech bubble body
            ChatBubbleLockBodyShape()
                .stroke(color, style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round))
                .frame(width: 17, height: 13.5)
                .offset(y: 2.0)

            // Subtle horizontal message lines inside bubble
            VStack(alignment: .leading, spacing: 2.2) {
                Capsule()
                    .fill(color)
                    .frame(width: 9.0, height: 1.3)
                Capsule()
                    .fill(color)
                    .frame(width: 9.0, height: 1.3)
                Capsule()
                    .fill(color)
                    .frame(width: 5.2, height: 1.3)
            }
            .offset(y: 0.95)
        }
        .frame(width: 24, height: 24)
        .scaleEffect(iconScale)
        .rotationEffect(.degrees(tiltDegrees))
        .onAppear {
            playLockAnimation()
        }
        .onChange(of: trigger) { _ in
            playLockAnimation()
        }
    }

    private func playLockAnimation() {
        shackleLift = -3.4
        tiltDegrees = -7
        iconScale = 0.88
        withAnimation(.spring(response: 0.36, dampingFraction: 0.52).delay(0.06)) {
            shackleLift = 0
            tiltDegrees = 0
            iconScale = 1.0
        }
    }
}

private struct LockShackleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = rect.width / 2.0
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addArc(
            center: CGPoint(x: rect.midX, y: rect.minY + radius),
            radius: radius,
            startAngle: .degrees(180),
            endAngle: .degrees(0),
            clockwise: false
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return path
    }
}

private struct ChatBubbleLockBodyShape: Shape {
    func path(in rect: CGRect) -> Path {
        let r: CGFloat = 3.0
        let bottomY = rect.maxY - 2.2
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addArc(
            center: CGPoint(x: rect.maxX - r, y: rect.minY + r),
            radius: r,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: bottomY - r))
        path.addArc(
            center: CGPoint(x: rect.maxX - r, y: bottomY - r),
            radius: r,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )
        path.addLine(to: CGPoint(x: rect.minX + 6.2, y: bottomY))
        path.addLine(to: CGPoint(x: rect.minX + 2.8, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + 2.8, y: bottomY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: bottomY))
        path.addArc(
            center: CGPoint(x: rect.minX + r, y: bottomY - r),
            radius: r,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addArc(
            center: CGPoint(x: rect.minX + r, y: rect.minY + r),
            radius: r,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )
        path.closeSubpath()
        return path
    }
}

/// Observes the enclosing List's UIScrollView so Locked chats ONLY reveals when the user
/// starts dragging at the very top of the chat list and intentionally pulls hard downward.
private struct MessagesTopOverscrollDetector: UIViewRepresentable {
    let isEnabled: Bool
    let isRevealed: Bool
    let onReveal: () -> Void
    let onHide: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> ObserverHostView {
        let view = ObserverHostView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onWindowAttach = { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.attachIfNeeded(from: view)
        }
        return view
    }

    func updateUIView(_ uiView: ObserverHostView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attachIfNeeded(from: uiView)
    }

    static func dismantleUIView(_ uiView: ObserverHostView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class ObserverHostView: UIView {
        var onWindowAttach: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                onWindowAttach?()
            }
        }
    }

    final class Coordinator: NSObject {
        var parent: MessagesTopOverscrollDetector
        private weak var scrollView: UIScrollView?
        private var offsetObservation: NSKeyValueObservation?
        private var wasDragging = false
        private var dragStartedAtTop = false
        private var didTriggerThisDrag = false
        private let revealThreshold: CGFloat = 92.0
        private let hideThreshold: CGFloat = -36.0

        init(parent: MessagesTopOverscrollDetector) {
            self.parent = parent
            super.init()
        }

        deinit {
            detach()
        }

        func attachIfNeeded(from view: UIView) {
            if let existing = scrollView, existing.window != nil {
                return
            }
            detach()
            guard let found = findEnclosingScrollView(startingAt: view) else {
                return
            }
            scrollView = found
            found.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))
            offsetObservation = found.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
                self?.evaluate(scrollView: sv)
            }
        }

        func detach() {
            offsetObservation?.invalidate()
            offsetObservation = nil
            if let sv = scrollView {
                sv.panGestureRecognizer.removeTarget(self, action: #selector(handlePan(_:)))
            }
            scrollView = nil
            wasDragging = false
            dragStartedAtTop = false
            didTriggerThisDrag = false
        }

        private func findEnclosingScrollView(startingAt view: UIView) -> UIScrollView? {
            var current: UIView? = view.superview
            while let candidate = current {
                if let sv = candidate as? UIScrollView {
                    return sv
                }
                current = candidate.superview
            }
            return nil
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            guard let sv = scrollView else { return }
            let pullFromTop = -(sv.contentOffset.y + sv.adjustedContentInset.top)
            switch recognizer.state {
            case .began:
                wasDragging = true
                didTriggerThisDrag = false
                // Strictly require starting at the very top of the chat rows (never mid-list).
                dragStartedAtTop = (pullFromTop >= -4.0)
            case .ended, .cancelled, .failed:
                wasDragging = false
                dragStartedAtTop = false
                didTriggerThisDrag = false
            default:
                break
            }
        }

        private func evaluate(scrollView sv: UIScrollView) {
            let pullFromTop = -(sv.contentOffset.y + sv.adjustedContentInset.top)
            let isDragging = sv.isDragging

            if !isDragging {
                if wasDragging {
                    wasDragging = false
                    dragStartedAtTop = false
                    didTriggerThisDrag = false
                }
                return
            }

            if !parent.isEnabled {
                return
            }

            if !wasDragging {
                wasDragging = true
                didTriggerThisDrag = false
                dragStartedAtTop = (pullFromTop >= -4.0 && pullFromTop <= 18.0)
            }

            if !parent.isRevealed {
                let translation = sv.panGestureRecognizer.translation(in: sv)
                if dragStartedAtTop &&
                    !didTriggerThisDrag &&
                    pullFromTop >= revealThreshold &&
                    translation.y >= 88.0 &&
                    abs(translation.x) < 42.0 {
                    didTriggerThisDrag = true
                    dragStartedAtTop = false
                    DispatchQueue.main.async { [weak self] in
                        self?.parent.onReveal()
                    }
                }
            } else if pullFromTop < hideThreshold {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onHide()
                }
            }
        }
    }
}

/// Disables UIKit's status-bar/top-edge scrollsToTop gesture on the enclosing UIScrollView
/// so tapping near the navigation bar icons never jumps unexpectedly to the first message.
struct DisableScrollToTop: UIViewRepresentable {
    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        uiView.apply()
    }

    final class HostView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        func apply() {
            var current: UIView? = superview
            while let candidate = current {
                if let sv = candidate as? UIScrollView {
                    sv.scrollsToTop = false
                    return
                }
                current = candidate.superview
            }
        }
    }
}

private struct SmsThreadRowContent: View {
    @ObservedObject var client: ActorClient
    let thread: SmsThread
    let isPinned: Bool
    let isUnread: Bool
    let isLocked: Bool

    var body: some View {
        let hasLatestOtp = thread.latest.direction != "out" && OtpExtractor.extractCode(from: thread.latest.body, sender: thread.latest.address) != nil
        let parsedReply = client.parsedQuotesById[thread.latest.id]
        let previewText = parsedReply?.reply ?? thread.latest.body
        HStack(alignment: .center, spacing: 12) {
            Circle()
                .fill(client.appAccentTheme.color.opacity(isUnread ? 0.28 : 0.18))
                .frame(width: 40, height: 40)
                .overlay(
                    Image(systemName: hasLatestOtp ? "key.fill" : (thread.latest.direction == "out" ? "arrow.up.right" : "arrow.down.left"))
                        .font(.caption.bold())
                        .foregroundColor(client.appAccentTheme.deepColor)
                )
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(client.contactName(for: thread.address) ?? thread.address)
                        .font(isUnread ? .headline.weight(.bold) : .headline)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    if isLocked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(client.appAccentTheme.deepColor)
                    }
                    if hasLatestOtp {
                        Text("OTP")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(client.appAccentTheme.deepColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(client.appAccentTheme.color.opacity(0.18))
                            .cornerRadius(4)
                    }
                    Spacer()
                    Text("SIM \(thread.latest.simSlot + 1)")
                        .font(.caption2)
                        .foregroundColor(isUnread ? client.appAccentTheme.deepColor : .secondary)
                }
                HStack(spacing: 4) {
                    if parsedReply != nil {
                        Image(systemName: "arrowshape.turn.up.left.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    Text("\(thread.latest.direction == "out" ? "You: " : "")\(previewText)")
                        .font(isUnread ? .subheadline.weight(.medium) : .subheadline)
                        .foregroundColor(isUnread ? .primary : .secondary)
                        .lineLimit(2)
                }
            }
        }
        .overlay(alignment: .leading) {
            if isUnread {
                Circle()
                    .fill(client.appAccentTheme.color)
                    .frame(width: 8, height: 8)
                    .offset(x: -11)
            }
        }
        .padding(.vertical, 2)
    }
}

struct IosMessagesView: View {
    @ObservedObject var client: ActorClient
    @Binding var openAddress: String?
    @Binding var isInThread: Bool

    @State private var searchText = ""
    @State private var showOtpOnly = false
    @State private var copiedOtpId: String? = nil
    @State private var navPath: [String] = []
    @State private var showLockedChatsRow = false
    @State private var lockedIconAnimTrigger = 0
    @State private var lockedRowRevealTime: Date = .distantPast
    @State private var lockedViewSettled = false
    @State private var showLockedChatsCover = false
    @State private var lockedCoverInitialThread: String? = nil
    @State private var lockAuthError: String? = nil
    @State private var lockNotice: String? = nil
    @State private var isAuthenticatingLock = false
    @State private var pendingCallAddress: String? = nil

    private func buildThreads(lockedOnly: Bool) -> [SmsThread] {
        var latestByKey: [String: SmsMessageEntry] = [:]
        for msg in client.smsMessages {
            let key = ActorClient.threadMatchKey(msg.address)
            let isLocked = client.isThreadKeyLocked(key)
            if isLocked != lockedOnly { continue }
            if let existing = latestByKey[key] {
                if msg.timestamp >= existing.timestamp {
                    latestByKey[key] = msg
                }
            } else {
                latestByKey[key] = msg
            }
        }
        return latestByKey
            .sorted { a, b in
                let pinnedA = client.isThreadPinned(address: a.value.address)
                let pinnedB = client.isThreadPinned(address: b.value.address)
                if pinnedA != pinnedB {
                    return pinnedA
                }
                return a.value.timestamp > b.value.timestamp
            }
            .map { SmsThread(id: $0.key, address: $0.value.address, latest: $0.value) }
    }

    private var allThreads: [SmsThread] {
        buildThreads(lockedOnly: false)
    }

    private var lockedThreads: [SmsThread] {
        buildThreads(lockedOnly: true)
    }

    private func threadContainsOtp(_ thread: SmsThread) -> Bool {
        client.smsMessages.contains { msg in
            ActorClient.threadMatchKey(msg.address) == thread.id &&
            msg.direction != "out" &&
            OtpExtractor.extractCode(from: msg.body, sender: msg.address) != nil
        }
    }

    private var filteredThreads: [SmsThread] {
        let base = showOtpOnly ? allThreads.filter { threadContainsOtp($0) } : allThreads
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter { thread in
            let name = client.contactName(for: thread.address) ?? ""
            if thread.address.localizedCaseInsensitiveContains(q) || name.localizedCaseInsensitiveContains(q) {
                return true
            }
            return client.smsMessages.contains { msg in
                ActorClient.threadMatchKey(msg.address) == thread.id &&
                msg.body.localizedCaseInsensitiveContains(q)
            }
        }
    }

    private func requestUnlockLockedChats(initialThread: String? = nil) {
        guard !isAuthenticatingLock else { return }
        if client.lockedThreadKeys.isEmpty {
            lockNotice = "Touch and hold any chat and tap Lock to move it here."
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                if lockNotice == "Touch and hold any chat and tap Lock to move it here." {
                    withAnimation { lockNotice = nil }
                }
            }
            return
        }
        isAuthenticatingLock = true
        client.authenticateForLockedChats { success, errorMsg in
            isAuthenticatingLock = false
            if success {
                client.isLockedChatsUnlocked = true
                lockedCoverInitialThread = initialThread
                showLockedChatsCover = true
                showLockedChatsRow = false
            } else if let errorMsg, !errorMsg.isEmpty {
                lockAuthError = errorMsg
            }
        }
    }

    private func lockThreadWithHint(_ address: String) {
        let nowLocked = client.toggleLockThread(address: address)
        if nowLocked {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                showLockedChatsRow = false
                lockNotice = "Chat locked. Pull down to reveal."
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                withAnimation(.easeOut(duration: 0.25)) {
                    if lockNotice == "Chat locked. Pull down to reveal." {
                        lockNotice = nil
                    }
                }
            }
        }
    }

    private func applyPendingNavigation() {
        if client.requestedOtpFilter {
            showOtpOnly = true
            client.requestedOtpFilter = false
        }
        if client.requestedOpenLockedChats {
            let target = client.pendingLockedThreadAddress
            client.requestedOpenLockedChats = false
            client.pendingLockedThreadAddress = nil
            requestUnlockLockedChats(initialThread: target)
            return
        }
        if let target = openAddress?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty {
            openAddress = nil
            if client.isThreadLocked(address: target) {
                requestUnlockLockedChats(initialThread: target)
            } else {
                navPath = [target]
            }
            return
        }
        if client.requestedCompose {
            let target = (client.requestedThreadAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            client.requestedCompose = false
            client.requestedThreadAddress = nil
            if !target.isEmpty && client.isThreadLocked(address: target) {
                requestUnlockLockedChats(initialThread: target)
            } else {
                navPath = [target.isEmpty ? "__NEW__" : target]
            }
        } else if let target = client.requestedThreadAddress, !target.isEmpty {
            client.requestedThreadAddress = nil
            if client.isThreadLocked(address: target) {
                requestUnlockLockedChats(initialThread: target)
            } else {
                navPath = [target]
            }
        }
    }

    var body: some View {
        NavigationStack(path: $navPath) {
            VStack(spacing: 0) {
                if let otp = client.latestOtp, !client.isThreadLocked(address: otp.sender) {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield.fill")
                            .font(.title3)
                            .foregroundColor(client.appAccentTheme.deepColor)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text("\(otp.brand) OTP")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.primary)
                                Text(otp.code)
                                    .font(.subheadline.monospacedDigit().bold())
                                    .foregroundColor(client.appAccentTheme.deepColor)
                            }
                            Text(copiedOtpId == otp.id || otp.copiedAutomatically ? "Copied to clipboard — ready to paste" : "Tap Copy to paste into your banking app")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Button(copiedOtpId == otp.id ? "Copied" : "Copy") {
                            client.copyOtp(otp.code)
                            copiedOtpId = otp.id
                        }
                        .font(.caption.bold())
                        .buttonStyle(.borderedProminent)
                        .tint(client.appAccentTheme.color)
                        Button {
                            client.dismissLatestOtp()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.bold())
                                .foregroundColor(.secondary)
                                .padding(4)
                        }
                        .accessibilityLabel("Dismiss OTP banner")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(.secondarySystemBackground))
                    .overlay(alignment: .bottom) {
                        Divider()
                    }
                }
                if let notice = lockNotice {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                            .font(.caption.bold())
                            .foregroundColor(client.appAccentTheme.deepColor)
                        Text(notice)
                            .font(.caption.weight(.medium))
                            .foregroundColor(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(client.appAccentTheme.color.opacity(0.12))
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                List {
                    if !lockedThreads.isEmpty {
                        Color.clear
                            .frame(height: 0.1)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                            .background(
                                MessagesTopOverscrollDetector(
                                    isEnabled: lockedViewSettled && !lockedThreads.isEmpty,
                                    isRevealed: showLockedChatsRow,
                                    onReveal: {
                                        guard lockedViewSettled, !lockedThreads.isEmpty, !showLockedChatsRow else { return }
                                        CallHaptics.controlTap()
                                        lockedRowRevealTime = Date()
                                        lockedIconAnimTrigger += 1
                                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                            showLockedChatsRow = true
                                        }
                                    },
                                    onHide: {
                                        guard showLockedChatsRow else { return }
                                        guard Date().timeIntervalSince(lockedRowRevealTime) > 0.65 else { return }
                                        withAnimation(.easeOut(duration: 0.18)) {
                                            showLockedChatsRow = false
                                        }
                                    }
                                )
                            )
                    }

                    if showLockedChatsRow && !lockedThreads.isEmpty {
                        let lockedUnread = client.unreadLockedMessagesCount
                        Button {
                            CallHaptics.controlTap()
                            lockedIconAnimTrigger += 1
                            requestUnlockLockedChats()
                        } label: {
                            VStack(spacing: 0) {
                                HStack(alignment: .center, spacing: 12) {
                                    AnimatedLockedChatIcon(
                                        color: Color(.secondaryLabel),
                                        trigger: lockedIconAnimTrigger
                                    )
                                    .frame(width: 40, height: 32)

                                    Text("Locked chats")
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundColor(Color(.secondaryLabel))
                                        .lineLimit(1)

                                    Spacer(minLength: 8)

                                    if lockedUnread > 0 {
                                        Circle()
                                            .fill(client.appAccentTheme.color)
                                            .frame(width: 7, height: 7)
                                    }
                                }
                                .frame(height: 46)
                                .padding(.horizontal, 16)
                                .contentShape(Rectangle())

                                Rectangle()
                                    .fill(Color(.separator).opacity(0.65))
                                    .frame(height: 0.5)
                                    .padding(.leading, 68)
                                    .padding(.trailing, 16)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if filteredThreads.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(showOtpOnly ? "No Verification Codes" : (searchText.isEmpty ? "No Synced Messages" : "No Matching Messages"))
                                .font(.headline)
                            Text(showOtpOnly ? "Incoming JazzCash, Easypaisa, and banking OTPs will appear here." : (searchText.isEmpty ? (lockedThreads.isEmpty ? "All sent and received texts sync automatically from your Actual phone." : "Pull down firmly from the top to reveal Locked chats.") : "Try another name, phone number, or word."))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 8)
                    } else {
                        ForEach(filteredThreads) { thread in
                            let isPinned = client.isThreadPinned(address: thread.address)
                            let isUnread = client.isThreadUnread(address: thread.address)
                            let isBlocked = client.isBlocked(thread.address)
                            let canCall = isDialableAddress(thread.address) && client.canPlaceCalls
                            NavigationLink(value: thread.address) {
                                SmsThreadRowContent(
                                    client: client,
                                    thread: thread,
                                    isPinned: isPinned,
                                    isUnread: isUnread,
                                    isLocked: false
                                )
                            }
                            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                            .listRowBackground(isUnread ? client.appAccentTheme.color.opacity(0.09) : Color.clear)
                            .contextMenu {
                                Button {
                                    if isUnread {
                                        client.markThreadRead(address: thread.address)
                                    } else {
                                        client.markThreadUnread(address: thread.address)
                                    }
                                } label: {
                                    Label(isUnread ? "Mark as Read" : "Mark as Unread", systemImage: isUnread ? "envelope.open" : "envelope.badge")
                                }
                                Button {
                                    client.togglePinThread(address: thread.address)
                                } label: {
                                    Label(isPinned ? "Unpin Chat" : "Pin Chat", systemImage: isPinned ? "pin.slash" : "pin")
                                }
                                if canCall {
                                    Button {
                                        pendingCallAddress = thread.address
                                    } label: {
                                        Label("Call", systemImage: "phone")
                                    }
                                }
                                Button {
                                    lockThreadWithHint(thread.address)
                                } label: {
                                    Label("Lock Chat", systemImage: "lock")
                                }
                                Divider()
                                Button(role: isBlocked ? nil : .destructive) {
                                    if isBlocked {
                                        client.unblockNumber(thread.address)
                                    } else {
                                        client.blockNumber(thread.address)
                                    }
                                } label: {
                                    Label(isBlocked ? "Unblock Sender" : "Block Sender", systemImage: isBlocked ? "checkmark.shield" : "hand.raised")
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollDismissesKeyboard(.interactively)

                // Persistent bottom search bar (iOS Messages style)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField("Search number, contact, or message", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(12)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.systemBackground))
            }
            .navigationTitle("Messages")
            .navigationDestination(for: String.self) { address in
                IosSmsThreadView(client: client, address: address)
            }
            .onAppear {
                showLockedChatsRow = false
                lockedViewSettled = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    lockedViewSettled = true
                }
                client.syncMessages()
                applyPendingNavigation()
                isInThread = !navPath.isEmpty
            }
            .onDisappear {
                showLockedChatsRow = false
                lockedViewSettled = false
            }
            .onChange(of: navPath) { nextPath in
                isInThread = !nextPath.isEmpty
            }
            .onChange(of: client.requestedCompose) { next in
                if next {
                    applyPendingNavigation()
                }
            }
            .onChange(of: client.requestedOtpFilter) { next in
                if next {
                    applyPendingNavigation()
                }
            }
            .onChange(of: client.requestedThreadAddress) { next in
                if next != nil {
                    applyPendingNavigation()
                }
            }
            .onChange(of: client.requestedOpenLockedChats) { next in
                if next {
                    applyPendingNavigation()
                }
            }
            .onChange(of: client.isLockedChatsUnlocked) { unlocked in
                if !unlocked && showLockedChatsCover {
                    showLockedChatsCover = false
                    lockedCoverInitialThread = nil
                }
            }
            .fullScreenCover(isPresented: $showLockedChatsCover, onDismiss: {
                client.relockChats()
                lockedCoverInitialThread = nil
            }) {
                IosLockedChatsView(
                    client: client,
                    initialThreadAddress: lockedCoverInitialThread,
                    onClose: {
                        client.relockChats()
                        showLockedChatsCover = false
                    }
                )
            }
            .alert("Locked Chats", isPresented: Binding(
                get: { lockAuthError != nil },
                set: { if !$0 { lockAuthError = nil } }
            )) {
                Button("OK", role: .cancel) { lockAuthError = nil }
            } message: {
                Text(lockAuthError ?? "")
            }
            .alert(
                "Call \(pendingCallAddress.map { client.contactName(for: $0) ?? $0 } ?? "")?",
                isPresented: Binding(
                    get: { pendingCallAddress != nil },
                    set: { if !$0 { pendingCallAddress = nil } }
                )
            ) {
                Button("Cancel", role: .cancel) { pendingCallAddress = nil }
                Button("Call") {
                    if let target = pendingCallAddress {
                        pendingCallAddress = nil
                        client.placeCall(target)
                    }
                }
            } message: {
                if let addr = pendingCallAddress, let name = client.contactName(for: addr), !name.isEmpty {
                    Text(addr)
                } else {
                    Text("Place a call using your Actual phone?")
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Button {
                            showOtpOnly = false
                        } label: {
                            Label("All Messages", systemImage: showOtpOnly ? "tray" : "checkmark")
                        }
                        Button {
                            showOtpOnly = true
                        } label: {
                            Label("Verification Codes", systemImage: showOtpOnly ? "checkmark" : "lock.shield")
                        }
                    } label: {
                        Image(systemName: showOtpOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityLabel("Filter messages")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        navPath = ["__NEW__"]
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("New Message")
                }
            }
            .onChange(of: openAddress) { next in
                if let next, !next.isEmpty {
                    openAddress = nil
                    if client.isThreadLocked(address: next) {
                        requestUnlockLockedChats(initialThread: next)
                    } else {
                        navPath = [next]
                    }
                }
            }
        }
    }
}

struct IosLockedChatsView: View {
    @ObservedObject var client: ActorClient
    let initialThreadAddress: String?
    let onClose: () -> Void

    @State private var navPath: [String] = []
    @State private var didOpenInitial = false
    @State private var pendingCallAddress: String? = nil

    private var lockedThreads: [SmsThread] {
        var latestByKey: [String: SmsMessageEntry] = [:]
        for msg in client.smsMessages {
            let key = ActorClient.threadMatchKey(msg.address)
            guard client.isThreadKeyLocked(key) else { continue }
            if let existing = latestByKey[key] {
                if msg.timestamp >= existing.timestamp {
                    latestByKey[key] = msg
                }
            } else {
                latestByKey[key] = msg
            }
        }
        return latestByKey
            .sorted { a, b in
                let pinnedA = client.isThreadPinned(address: a.value.address)
                let pinnedB = client.isThreadPinned(address: b.value.address)
                if pinnedA != pinnedB {
                    return pinnedA
                }
                return a.value.timestamp > b.value.timestamp
            }
            .map { SmsThread(id: $0.key, address: $0.value.address, latest: $0.value) }
    }

    var body: some View {
        ZStack {
            if client.isLockedChatsUnlocked {
                NavigationStack(path: $navPath) {
                    List {
                        if lockedThreads.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "lock.open.fill")
                                    .font(.largeTitle)
                                    .foregroundColor(.secondary)
                                Text("No Locked Chats")
                                    .font(.headline)
                                Text("Touch and hold any message thread in Messages and tap Lock to keep it private here.")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                            .listRowSeparator(.hidden)
                        } else {
                            ForEach(lockedThreads) { thread in
                                let isPinned = client.isThreadPinned(address: thread.address)
                                let isUnread = client.isThreadUnread(address: thread.address)
                                let isBlocked = client.isBlocked(thread.address)
                                let canCall = isDialableAddress(thread.address) && client.canPlaceCalls
                                NavigationLink(value: thread.address) {
                                    SmsThreadRowContent(
                                        client: client,
                                        thread: thread,
                                        isPinned: isPinned,
                                        isUnread: isUnread,
                                        isLocked: true
                                    )
                                }
                                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                                .listRowBackground(isUnread ? client.appAccentTheme.color.opacity(0.09) : Color.clear)
                                .contextMenu {
                                    Button {
                                        client.toggleLockThread(address: thread.address)
                                        if client.lockedThreadKeys.isEmpty {
                                            onClose()
                                        }
                                    } label: {
                                        Label("Unlock Chat", systemImage: "lock.open")
                                    }
                                    Button {
                                        if isUnread {
                                            client.markThreadRead(address: thread.address)
                                        } else {
                                            client.markThreadUnread(address: thread.address)
                                        }
                                    } label: {
                                        Label(isUnread ? "Mark as Read" : "Mark as Unread", systemImage: isUnread ? "envelope.open" : "envelope.badge")
                                    }
                                    Button {
                                        client.togglePinThread(address: thread.address)
                                    } label: {
                                        Label(isPinned ? "Unpin Chat" : "Pin Chat", systemImage: isPinned ? "pin.slash" : "pin")
                                    }
                                    if canCall {
                                        Button {
                                            pendingCallAddress = thread.address
                                        } label: {
                                            Label("Call", systemImage: "phone")
                                        }
                                    }
                                    Divider()
                                    Button(role: isBlocked ? nil : .destructive) {
                                        if isBlocked {
                                            client.unblockNumber(thread.address)
                                        } else {
                                            client.blockNumber(thread.address)
                                        }
                                    } label: {
                                        Label(isBlocked ? "Unblock Sender" : "Block Sender", systemImage: isBlocked ? "checkmark.shield" : "hand.raised")
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .navigationTitle("Locked Chats")
                    .navigationDestination(for: String.self) { address in
                        IosSmsThreadView(client: client, address: address, insideLockedFolder: true)
                    }
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button {
                                onClose()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "lock.fill")
                                        .font(.caption.bold())
                                    Text("Lock & Close")
                                }
                            }
                        }
                    }
                    .onAppear {
                        if !didOpenInitial, let target = initialThreadAddress, !target.isEmpty, client.isThreadLocked(address: target) {
                            didOpenInitial = true
                            navPath = [target]
                        }
                    }
                    .alert(
                        "Call \(pendingCallAddress.map { client.contactName(for: $0) ?? $0 } ?? "")?",
                        isPresented: Binding(
                            get: { pendingCallAddress != nil },
                            set: { if !$0 { pendingCallAddress = nil } }
                        )
                    ) {
                        Button("Cancel", role: .cancel) { pendingCallAddress = nil }
                        Button("Call") {
                            if let target = pendingCallAddress {
                                pendingCallAddress = nil
                                client.placeCall(target)
                            }
                        }
                    } message: {
                        if let addr = pendingCallAddress, let name = client.contactName(for: addr), !name.isEmpty {
                            Text(addr)
                        } else {
                            Text("Place a call using your Actual phone?")
                        }
                    }
                }
            } else {
                // Privacy shield prevents app-switcher snapshots from revealing locked conversations
                VStack(spacing: 14) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundColor(client.appAccentTheme.deepColor)
                    Text("Locked Chats")
                        .font(.title3.bold())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemBackground).ignoresSafeArea())
            }
        }
    }
}

