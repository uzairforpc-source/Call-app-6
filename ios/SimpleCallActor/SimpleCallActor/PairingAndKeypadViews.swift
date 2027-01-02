import SwiftUI
import UIKit

struct IosPairingScreen: View {
    @ObservedObject var client: ActorClient
    @State private var passcode = ""
    @State private var showManualIp = false
    @State private var showConfigImporter = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Connect to Actual Phone")
                            .font(.title.bold())
                        Text(client.statusDetail)
                            .font(.subheadline)
                            .foregroundColor(client.connectionState == .foundNeedsPasscode ? .green : .secondary)
                    }

                    if let error = client.errorBanner {
                        Text(error)
                            .font(.footnote)
                            .foregroundColor(.red)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.red.opacity(0.08))
                            .cornerRadius(12)
                    }

                    VStack(alignment: .leading, spacing: 14) {
                        Text("Enter the 6-digit passcode shown on your Actual phone after joining its Hotspot. You only need to do this once.")
                            .font(.footnote)
                            .foregroundColor(.secondary)

                        TextField("000000", text: $passcode)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.center)
                            .font(.system(size: 28, weight: .semibold, design: .monospaced))
                            .padding()
                            .background(Color(.secondarySystemBackground))
                            .cornerRadius(14)
                            .onChange(of: passcode) { newValue in
                                passcode = String(newValue.filter(\.isNumber).prefix(6))
                            }

                        Button {
                            client.submitPasscode(passcode)
                        } label: {
                            Text("Bind Phones")
                                .font(.headline)
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(Color(red: 0.20, green: 0.78, blue: 0.35))
                                .cornerRadius(14)
                        }

                        Button {
                            client.startDiscovery()
                        } label: {
                            Text("Search Hotspot Again")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(18)
                    .background(Color(.systemBackground))
                    .cornerRadius(18)
                    .shadow(color: .black.opacity(0.05), radius: 8, y: 2)

                    DisclosureGroup("Actual Phone Address (Optional)", isExpanded: $showManualIp) {
                        VStack(spacing: 10) {
                            TextField("192.168.43.1", text: $client.manualHostIp)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled(true)
                                .textFieldStyle(.roundedBorder)
                            Button("Connect to Address") {
                                client.connectWithManualIp(client.manualHostIp)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(.top, 8)
                    }
                    .font(.footnote)

                    VStack(alignment: .leading, spacing: 10) {
                        Label("Reinstalled Phone App? Restore Connection", systemImage: "folder.badge.gearshape")
                            .font(.subheadline.weight(.semibold))
                        Text("If you saved a connection backup file before uninstalling, pick it once to reconnect automatically without a new passcode.")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        Button {
                            showConfigImporter = true
                        } label: {
                            Label("Restore from Backup File", systemImage: "square.and.arrow.down.on.square")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(red: 0.20, green: 0.78, blue: 0.35))

                        Button {
                            let pasted = UIPasteboard.general.string ?? ""
                            client.importPeerConfigJson(pasted)
                        } label: {
                            Label("Restore from Clipboard Text", systemImage: "doc.on.clipboard")
                                .font(.caption.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(16)
                    .background(Color(.systemBackground))
                    .cornerRadius(16)
                    .shadow(color: .black.opacity(0.04), radius: 6, y: 2)
                    .fileImporter(
                        isPresented: $showConfigImporter,
                        allowedContentTypes: [.json],
                        allowsMultipleSelection: false
                    ) { result in
                        switch result {
                        case .success(let urls):
                            if let first = urls.first {
                                _ = client.importPeerConfigFile(url: first)
                            }
                        case .failure(let error):
                            client.errorBanner = "Could not open backup file: \(error.localizedDescription)"
                        }
                    }
                }
                .padding(24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Phone")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct IosKeypadView: View {
    @ObservedObject var client: ActorClient
    @Binding var dialNumber: String
    @Binding var isKeypadExpanded: Bool
    var onMessage: (String) -> Void = { _ in }

    private let rows: [[(String, String)]] = [
        [("1", ""), ("2", "ABC"), ("3", "DEF")],
        [("4", "GHI"), ("5", "JKL"), ("6", "MNO")],
        [("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ")],
        [("*", ""), ("0", "+"), ("#", "")]
    ]

    private var t9Matches: [ContactEntry] {
        let q = dialNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !EmergencyGuard.isUssdCode(q) else { return [] }
        var pool: [ContactEntry] = client.contacts
        var seen = Set(pool.map { ActorClient.phoneMatchKey($0.phone) })
        for rec in client.recents {
            let key = ActorClient.phoneMatchKey(rec.number)
            if !key.isEmpty && !seen.contains(key) {
                seen.insert(key)
                pool.append(ContactEntry(id: "rec-\(key)", name: client.contactName(for: rec.number) ?? rec.number, phone: rec.number))
            }
        }
        return pool.compactMap { entry -> (Int, ContactEntry)? in
            guard let score = T9SearchHelper.matchScore(query: q, name: entry.name, phone: entry.phone) else { return nil }
            return (score, entry)
        }
        .sorted { a, b in
            if a.0 != b.0 { return a.0 < b.0 }
            return a.1.name.localizedCaseInsensitiveCompare(b.1.name) == .orderedAscending
        }
        .prefix(20)
        .map { $0.1 }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(client.simSlots) { sim in
                    let selected = sim.slotIndex == client.selectedSimSlot
                    Button {
                        client.selectSimSlot(sim.slotIndex)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sim.label)
                                    .font(.caption.bold())
                                    .foregroundColor(selected ? Color(red: 0.08, green: 0.50, blue: 0.24) : .primary)
                                Text(sim.carrier)
                                    .font(.caption2)
                                    .lineLimit(1)
                                    .foregroundColor(sim.ready ? .secondary : .gray)
                            }
                            Spacer()
                            AndroidSignalBarsView(
                                bars: sim.signalBars,
                                networkType: sim.networkType ?? "",
                                activeColor: sim.ready ? (selected ? Color(red: 0.20, green: 0.78, blue: 0.35) : .primary) : .gray
                            )
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(selected ? Color(red: 0.92, green: 0.99, blue: 0.95) : Color(.secondarySystemBackground))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(selected ? Color(red: 0.20, green: 0.78, blue: 0.35) : Color.clear, lineWidth: 1.5)
                        )
                        .cornerRadius(12)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            if client.connectionState != .connected {
                Text(client.statusDetail)
                    .font(.caption)
                    .foregroundColor(.orange)
                    .padding(.horizontal, 16)
            }

            if let error = client.errorBanner {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
                    .padding(.horizontal, 16)
            }

            // Live T9 & number prefix search results (Android-style)
            if !t9Matches.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(t9Matches) { entry in
                            HStack(spacing: 10) {
                                Button {
                                    dialNumber = entry.phone
                                    client.requestCall(entry.phone)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.primary)
                                        Text(entry.phone)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    onMessage(entry.phone)
                                } label: {
                                    Image(systemName: "message.fill")
                                        .font(.caption)
                                        .foregroundColor(Color(red: 0.08, green: 0.50, blue: 0.24))
                                        .frame(width: 32, height: 32)
                                        .background(Color(red: 0.92, green: 0.99, blue: 0.95))
                                        .clipShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Message \(entry.name)")

                                Button {
                                    client.requestCall(entry.phone)
                                } label: {
                                    Image(systemName: "phone.fill")
                                        .font(.caption)
                                        .foregroundColor(.white)
                                        .frame(width: 32, height: 32)
                                        .background(Color(red: 0.20, green: 0.78, blue: 0.35))
                                        .clipShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Call \(entry.name)")
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            Divider().padding(.leading, 16)
                        }
                    }
                }
                .frame(maxHeight: isKeypadExpanded ? 148 : .infinity)
            } else {
                Spacer(minLength: 6)
            }

            if !dialNumber.isEmpty {
                VStack(spacing: 4) {
                    if let name = client.contactName(for: dialNumber) {
                        Text(name)
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(Color(red: 0.20, green: 0.78, blue: 0.35))
                    }
                    HStack(spacing: 10) {
                        Text(dialNumber)
                            .font(.system(size: dialNumber.count > 12 ? 26 : 34, weight: .regular))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .frame(maxWidth: .infinity)
                    }
                    .padding(.horizontal, 20)

                    HStack(spacing: 14) {
                        Text(EmergencyGuard.isUssdCode(dialNumber) ? "USSD code · \(selectedSimLabel)" : "Via \(selectedSimLabel)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        if !EmergencyGuard.isUssdCode(dialNumber) {
                            Button {
                                onMessage(dialNumber)
                            } label: {
                                Label("Send Message", systemImage: "message.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(Color(red: 0.08, green: 0.50, blue: 0.24))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.vertical, 4)
            } else if isKeypadExpanded {
                Spacer(minLength: 8)
            }

            if isKeypadExpanded {
                VStack(spacing: 12) {
                    ForEach(0..<rows.count, id: \.self) { rowIdx in
                        HStack(spacing: 24) {
                            ForEach(rows[rowIdx], id: \.0) { digit, letters in
                                Button {
                                    client.errorBanner = nil
                                    CallHaptics.controlTap()
                                    dialNumber += digit
                                } label: {
                                    VStack(spacing: 0) {
                                        Text(digit)
                                            .font(.system(size: 32, weight: .regular))
                                            .foregroundColor(.black)
                                        if !letters.isEmpty {
                                            Text(letters)
                                                .font(.system(size: 10, weight: .bold))
                                                .tracking(1.4)
                                                .foregroundColor(Color(.darkGray))
                                        }
                                    }
                                    .frame(width: 78, height: 78)
                                    .background(Color(red: 0.90, green: 0.90, blue: 0.92))
                                    .clipShape(Circle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            HStack(spacing: 24) {
                Color.clear
                    .frame(width: 78, height: 78)

                Button {
                    client.requestCall(dialNumber)
                } label: {
                    Image(systemName: "phone.fill")
                        .font(.system(size: 30))
                        .foregroundColor(.white)
                        .frame(width: 78, height: 78)
                        .background(client.canPlaceCalls ? client.appAccentTheme.color : Color.gray.opacity(0.45))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(client.connectionState != .connected || !client.isSocketAlive || client.callState != .idle)

                DialpadBackspaceButton(dialNumber: $dialNumber)
            }
            .padding(.top, 2)
            .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground).ignoresSafeArea(edges: .top))
    }

    private var selectedSimLabel: String {
        if let sim = client.simSlots.first(where: { $0.slotIndex == client.selectedSimSlot }) {
            return "\(sim.label) · \(sim.carrier)"
        }
        return "SIM \(client.selectedSimSlot + 1)"
    }
}

private struct DialpadBackspaceButton: View {
    @Binding var dialNumber: String

    @State private var isPressed: Bool = false
    @State private var eraseTask: Task<Void, Never>? = nil

    var body: some View {
        Image(systemName: "delete.left.fill")
            .font(.system(size: 24))
            .foregroundColor(Color(.systemGray))
            .frame(width: 78, height: 78)
            .contentShape(Circle())
            .scaleEffect(isPressed ? 0.88 : 1.0)
            .opacity(dialNumber.isEmpty ? 0.25 : (isPressed ? 0.72 : 1.0))
            .animation(.easeOut(duration: 0.1), value: isPressed)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !isPressed else { return }
                        isPressed = true
                        eraseOneCharacter(haptic: true)
                        startAcceleratingErase()
                    }
                    .onEnded { _ in
                        stopErasing()
                    }
            )
            .onDisappear {
                stopErasing()
            }
            .accessibilityLabel("Backspace (hold to erase faster)")
    }

    private func eraseOneCharacter(haptic: Bool) {
        guard !dialNumber.isEmpty else { return }
        dialNumber.removeLast()
        if haptic {
            CallHaptics.controlTap()
        }
    }

    private func startAcceleratingErase() {
        eraseTask?.cancel()
        eraseTask = Task {
            let startedAt = Date()
            try? await Task.sleep(nanoseconds: 340_000_000)
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(startedAt)
                let delayNs: UInt64
                if elapsed < 0.9 {
                    delayNs = 110_000_000
                } else if elapsed < 1.8 {
                    delayNs = 60_000_000
                } else {
                    delayNs = 32_000_000
                }
                let remaining = await MainActor.run { () -> Bool in
                    guard self.isPressed, !self.dialNumber.isEmpty else { return false }
                    self.dialNumber.removeLast()
                    CallHaptics.controlTap()
                    return !self.dialNumber.isEmpty
                }
                if !remaining { break }
                try? await Task.sleep(nanoseconds: delayNs)
            }
        }
    }

    private func stopErasing() {
        isPressed = false
        eraseTask?.cancel()
        eraseTask = nil
    }
}

/// Reliable 5-tab bottom bar (Control is merged inside Settings).
