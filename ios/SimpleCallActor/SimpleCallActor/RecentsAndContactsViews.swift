import SwiftUI
import UIKit

struct IosRecentsView: View {
    @ObservedObject var client: ActorClient
    let onRedial: (String, Int) -> Void
    @State private var filterMode: Int = 0 // 0 = All, 1 = Missed

    private var displayedRecents: [RecentCallEntry] {
        if filterMode == 1 {
            return client.recents.filter { $0.callType == "missed" || $0.callType == "rejected" }
        }
        return client.recents
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Filter", selection: $filterMode) {
                    Text("All").tag(0)
                    Text("Missed").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                List {
                    if displayedRecents.isEmpty {
                        Text(filterMode == 1 ? "No Missed Calls" : "No Recent Calls")
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(displayedRecents) { entry in
                            let isMissed = entry.callType == "missed" || entry.callType == "rejected"
                            Button {
                                onRedial(entry.number, entry.simSlot)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: iconName(for: entry.callType))
                                        .font(.caption.bold())
                                        .foregroundColor(isMissed ? .red : .secondary)
                                        .frame(width: 18)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(client.contactName(for: entry.number) ?? entry.number)
                                            .font(.headline)
                                            .foregroundColor(isMissed ? .red : .primary)
                                        Text("\(labelFor(entry.callType)) · SIM \(entry.simSlot + 1) · \(entry.durationSec)s · \(entry.timestamp)")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "phone.fill")
                                        .foregroundColor(Color(red: 0.20, green: 0.78, blue: 0.35))
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
            .navigationTitle("Recents")
            .onAppear {
                client.markRecentsSeen()
                client.syncCallLog()
            }
        }
    }

    private func iconName(for type: String?) -> String {
        switch type {
        case "incoming": return "phone.arrow.down.left.fill"
        case "missed", "rejected": return "phone.down.fill"
        default: return "phone.arrow.up.right.fill"
        }
    }

    private func labelFor(_ type: String?) -> String {
        switch type {
        case "incoming": return "Incoming"
        case "missed": return "Missed"
        case "rejected": return "Declined"
        default: return "Outgoing"
        }
    }
}

struct IosContactsView: View {
    @ObservedObject var client: ActorClient
    let onCall: (String) -> Void
    let onMessage: (String) -> Void

    @State private var searchText = ""
    @State private var showAddSheet = false
    @State private var newName = ""
    @State private var newPhone = ""

    private var filteredContacts: [ContactEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return client.contacts }
        return client.contacts.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.phone.contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("All Contacts (\(filteredContacts.count))") {
                    if filteredContacts.isEmpty {
                        Text("No contacts yet. Tap + above or open Settings → Contacts to sync or import.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(filteredContacts) { contact in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(contact.name)
                                        .font(.headline)
                                    Text(contact.phone)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Button {
                                    onMessage(contact.phone)
                                } label: {
                                    Image(systemName: "message.fill")
                                        .foregroundColor(.blue)
                                        .padding(8)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    onCall(contact.phone)
                                } label: {
                                    Image(systemName: "phone.fill")
                                        .foregroundColor(Color(red: 0.20, green: 0.78, blue: 0.35))
                                        .padding(8)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search Contacts")
            .navigationTitle("Contacts")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                NavigationStack {
                    Form {
                        TextField("Full Name", text: $newName)
                        TextField("Phone Number", text: $newPhone)
                            .keyboardType(.phonePad)
                    }
                    .navigationTitle("New Contact")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showAddSheet = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                client.addContact(name: newName, phone: newPhone)
                                newName = ""
                                newPhone = ""
                                showAddSheet = false
                            }
                            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || newPhone.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
            }
        }
    }
}

