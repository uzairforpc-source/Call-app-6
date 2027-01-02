import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ActorRootView: View {
    @ObservedObject var client: ActorClient
    @State private var selectedTab: Int = 2 // Keypad default
    @State private var dialNumber: String = ""
    @State private var pendingSmsAddress: String? = nil
    @State private var isKeypadExpanded: Bool = true
    @State private var isInsideSmsThread: Bool = false

    private func selectTab(_ index: Int) {
        if index == 2 && selectedTab == 2 {
            CallHaptics.controlTap()
            withAnimation(.easeInOut(duration: 0.2)) {
                isKeypadExpanded.toggle()
            }
            return
        }
        guard selectedTab != index else { return }
        CallHaptics.controlTap()
        selectedTab = index
        if index == 0 {
            client.markRecentsSeen()
            client.syncCallLog()
        } else if index == 3 {
            client.syncMessages()
        } else if index == 4 {
            client.requestDeviceState()
            client.refreshLocalRecordings()
        }
        if index != 3 {
            isInsideSmsThread = false
            client.relockChats()
        }
    }

    private var activeBannerDuration: String {
        let m = client.callDurationSec / 60
        let s = client.callDurationSec % 60
        return String(format: "%02d:%02d", m, s)
    }

    var body: some View {
        ZStack {
            Group {
                if client.isIncomingRinging {
                    IosIncomingCallScreen(client: client)
                } else if client.isInCall && !client.isCallMinimized {
                    IosInCallScreen(client: client)
                } else if !client.isBound {
                    IosPairingScreen(client: client)
                } else {
                    VStack(spacing: 0) {
                        if client.isInCall {
                            Button {
                                CallHaptics.controlTap()
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    client.isCallMinimized = false
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(Color.white)
                                        .frame(width: 8, height: 8)
                                    Text(client.contactName(for: client.activeNumber) ?? (client.activeNumber.isEmpty ? "Active Call" : client.activeNumber))
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(client.callState == .active ? activeBannerDuration : "Calling…")
                                        .font(.caption.monospacedDigit().weight(.bold))
                                    Image(systemName: "phone.fill")
                                        .font(.caption.weight(.bold))
                                }
                                .foregroundColor(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(client.callState == .active ? Color(red: 0.14, green: 0.68, blue: 0.34) : Color(red: 0.10, green: 0.48, blue: 0.88))
                            }
                            .buttonStyle(.plain)
                        }

                        ZStack {
                            switch selectedTab {
                            case 0:
                                IosRecentsView(client: client) { number, slot in
                                    dialNumber = number
                                    client.requestCall(number, preferredSimSlot: slot)
                                }
                            case 1:
                                IosContactsView(
                                    client: client,
                                    onCall: { number in
                                        dialNumber = number
                                        client.requestCall(number)
                                    },
                                    onMessage: { number in
                                        pendingSmsAddress = number
                                        selectTab(3)
                                    }
                                )
                            case 3:
                                IosMessagesView(
                                    client: client,
                                    openAddress: $pendingSmsAddress,
                                    isInThread: $isInsideSmsThread
                                )
                            case 4:
                                IosSettingsView(client: client)
                            default:
                                IosKeypadView(
                                    client: client,
                                    dialNumber: $dialNumber,
                                    isKeypadExpanded: $isKeypadExpanded,
                                    onMessage: { number in
                                        pendingSmsAddress = number
                                        selectTab(3)
                                    }
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if !(selectedTab == 3 && isInsideSmsThread) {
                            ActorBottomTabBar(
                                selectedTab: selectedTab,
                                isKeypadExpanded: isKeypadExpanded,
                                missedBadge: client.missedCallsCount,
                                messagesBadge: client.unreadMessagesCount,
                                activeColor: client.appAccentTheme.color,
                                onSelect: selectTab
                            )
                        }
                    }
                    .onChange(of: client.requestedTab) { next in
                        if let next {
                            selectTab(next)
                            client.requestedTab = nil
                        }
                    }
                }
            }

            if let ussd = client.ussdSession {
                IosUssdOverlay(
                    session: ussd,
                    onReply: { reply in
                        client.sendUssdReply(reply)
                    },
                    onDismiss: {
                        client.dismissUssdDialog()
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(((client.isInCall && !client.isCallMinimized) ? Color(red: 0.07, green: 0.11, blue: 0.18) : Color(.systemBackground)).ignoresSafeArea())
        .onChange(of: client.callState) { next in
            if next == .idle {
                dialNumber = ""
            }
        }
        .confirmationDialog(
            client.pendingCallSimPrompt.map { "Call \($0.displayName)" } ?? "Choose SIM",
            isPresented: Binding(
                get: { client.pendingCallSimPrompt != nil },
                set: { if !$0 { client.pendingCallSimPrompt = nil } }
            ),
            titleVisibility: .visible,
            presenting: client.pendingCallSimPrompt
        ) { prompt in
            ForEach(client.callableSimSlots()) { sim in
                Button(client.simDisplayName(for: sim)) {
                    client.pendingCallSimPrompt = nil
                    client.placeCall(prompt.number, simSlot: sim.slotIndex)
                }
            }
            Button("Cancel", role: .cancel) {
                client.pendingCallSimPrompt = nil
            }
        } message: { prompt in
            if prompt.displayName != prompt.number {
                Text("Select which SIM to call \(prompt.number)")
            } else {
                Text("Select which SIM to place this call from")
            }
        }
    }
}

struct IosReplyBubbleOverlay: View {
    let bubble: IncomingReplyBubble
    let onExpandReply: () -> Void
    let onSendReply: (String) -> Void
    let onOpenThread: () -> Void
    let onCopyOtp: (String) -> Void
    let onDismiss: () -> Void

    @State private var isReplying = false
    @State private var draft = ""
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(
                        LinearGradient(
                            colors: bubble.otpCode != nil
                                ? [Color(red: 0.05, green: 0.56, blue: 0.34), Color(red: 0.02, green: 0.38, blue: 0.24)]
                                : [Color(red: 0.30, green: 0.87, blue: 0.44), Color(red: 0.12, green: 0.72, blue: 0.30)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 40, height: 40)
                    .overlay(
                        Image(systemName: bubble.otpCode != nil ? "lock.shield.fill" : "message.fill")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.white)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(bubble.otpBrand ?? bubble.senderDisplay)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Text("SIM \(bubble.simSlot + 1)")
                            .font(.caption2.weight(.medium))
                            .foregroundColor(.secondary)
                    }
                    Text(bubble.body)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 4)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                        .padding(6)
                }
                .accessibilityLabel("Dismiss message bubble")
            }

            HStack(spacing: 8) {
                if let code = bubble.otpCode {
                    Button {
                        onCopyOtp(code)
                        copied = true
                    } label: {
                        Label(copied ? "Copied \(code)" : "Copy \(code)", systemImage: copied ? "checkmark.circle.fill" : "doc.on.doc")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color(red: 0.08, green: 0.56, blue: 0.30))
                            .cornerRadius(14)
                    }
                }

                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        isReplying.toggle()
                    }
                    if isReplying { onExpandReply() }
                } label: {
                    Label("Reply", systemImage: "arrowshape.turn.up.left.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(Color(red: 0.08, green: 0.50, blue: 0.24))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(red: 0.20, green: 0.78, blue: 0.35).opacity(0.16))
                        .cornerRadius(14)
                }

                Button(action: onOpenThread) {
                    Text("Open")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(14)
                }
                Spacer()
            }

            if isReplying {
                HStack(spacing: 8) {
                    TextField("Reply to \(bubble.senderDisplay)...", text: $draft)
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(18)
                    Button {
                        let text = draft
                        draft = ""
                        onSendReply(text)
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 30))
                            .foregroundColor(Color(red: 0.16, green: 0.76, blue: 0.32))
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(12)
        .background(Color(.systemBackground))
        .cornerRadius(20)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color(red: 0.20, green: 0.78, blue: 0.35).opacity(0.32), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 14, x: 0, y: 6)
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    if value.translation.height < -24 {
                        onDismiss()
                    }
                }
        )
    }
}

struct IosUssdOverlay: View {
    let session: UssdSessionState
    let onReply: (String) -> Void
    let onDismiss: () -> Void
    @State private var replyText: String = ""
    @FocusState private var replyFocused: Bool

    private var isInteractiveMenu: Bool {
        session.status == "menu" || session.canReply
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                if session.status == "running" {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.2)
                    Text("Running USSD Code")
                        .font(.headline)
                        .foregroundColor(.white)
                } else if isInteractiveMenu {
                    Text("USSD Menu")
                        .font(.headline)
                        .foregroundColor(.white)
                } else {
                    Text(session.status == "error" ? "USSD Error" : "Carrier Response")
                        .font(.headline)
                        .foregroundColor(session.status == "error" ? Color(red: 1.0, green: 0.45, blue: 0.42) : .white)
                }

                Text("\(session.code) · SIM \(session.simSlot + 1)")
                    .font(.caption.monospaced())
                    .foregroundColor(Color(white: 0.72))

                ScrollView {
                    Text(session.message)
                        .font(.body)
                        .foregroundColor(.white)
                        .multilineTextAlignment(isInteractiveMenu ? .leading : .center)
                        .frame(maxWidth: .infinity, alignment: isInteractiveMenu ? .leading : .center)
                        .padding(.horizontal, 4)
                }
                .frame(maxHeight: 240)

                if isInteractiveMenu {
                    HStack(spacing: 8) {
                        TextField("Enter reply (e.g. 1)", text: $replyText)
                            .textFieldStyle(.plain)
                            .keyboardType(.default)
                            .submitLabel(.send)
                            .focused($replyFocused)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .foregroundColor(.white)
                            .background(Color.white.opacity(0.12))
                            .cornerRadius(10)
                            .onSubmit {
                                let trimmed = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trimmed.isEmpty else { return }
                                replyText = ""
                                onReply(trimmed)
                            }

                        Button {
                            let trimmed = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            replyText = ""
                            onReply(trimmed)
                        } label: {
                            Text("Send")
                                .font(.headline)
                                .foregroundColor(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(Color(red: 0.20, green: 0.78, blue: 0.35))
                                .cornerRadius(10)
                        }
                        .disabled(replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .onAppear {
                        replyText = ""
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            replyFocused = true
                        }
                    }
                }

                Button {
                    onDismiss()
                } label: {
                    Text(isInteractiveMenu ? "Cancel Session" : (session.status == "running" ? "Cancel" : "Dismiss"))
                        .font(.headline)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color(white: 0.28))
                        .cornerRadius(12)
                }
            }
            .padding(22)
            .frame(maxWidth: 330)
            .background(Color(red: 0.15, green: 0.15, blue: 0.16))
            .cornerRadius(20)
            .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
            .padding(.horizontal, 24)
        }
    }
}

/// Half-transparent frosted glass call backdrop inspired by iOS wallpaper translucency.
/// iOS restricts third-party apps from reading the user's private Home Screen wallpaper image,
/// so we pair soft ambient color orbs with a dark-tinted `.ultraThinMaterial` glass layer.
struct AndroidSignalBarsView: View {
    let bars: Int
    let networkType: String
    let activeColor: Color

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            if !networkType.isEmpty {
                Text(networkType)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(bars > 0 ? activeColor : Color.gray.opacity(0.6))
            }
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(1...4, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(level <= bars ? activeColor : Color.gray.opacity(0.28))
                        .frame(width: 3, height: CGFloat(4 + level * 3))
                }
            }
            .frame(height: 16, alignment: .bottom)
        }
    }
}


private struct ActorBottomTabBar: View {
    let selectedTab: Int
    let isKeypadExpanded: Bool
    let missedBadge: Int
    let messagesBadge: Int
    var activeColor: Color = Color(red: 0.20, green: 0.78, blue: 0.35)
    let onSelect: (Int) -> Void

    private struct TabItemMeta {
        let index: Int
        let title: String
        let icon: String
        let badge: Int
    }

    private var items: [TabItemMeta] {
        [
            TabItemMeta(index: 0, title: "Recents", icon: "clock.fill", badge: missedBadge),
            TabItemMeta(index: 1, title: "Contacts", icon: "person.crop.circle.fill", badge: 0),
            TabItemMeta(index: 2, title: "Keypad", icon: isKeypadExpanded ? "circle.grid.3x3.fill" : "chevron.up.circle.fill", badge: 0),
            TabItemMeta(index: 3, title: "Messages", icon: "message.fill", badge: messagesBadge),
            TabItemMeta(index: 4, title: "Settings", icon: "gearshape.fill", badge: 0)
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 0) {
                ForEach(items, id: \.index) { item in
                    let isSelected = selectedTab == item.index
                    Button {
                        onSelect(item.index)
                    } label: {
                        VStack(spacing: 3) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 19, weight: isSelected ? .semibold : .regular))
                                    .frame(height: 22)

                                if item.badge > 0 {
                                    Text(item.badge > 99 ? "99+" : "\(item.badge)")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Color.red)
                                        .clipShape(Capsule())
                                        .offset(x: 10, y: -4)
                                }
                            }
                            Text(item.title)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .foregroundColor(isSelected ? activeColor : Color(.secondaryLabel))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 7)
                        .padding(.bottom, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.title)
                }
            }
            .background(Color(.systemBackground).ignoresSafeArea(edges: .bottom))
        }
    }
}

