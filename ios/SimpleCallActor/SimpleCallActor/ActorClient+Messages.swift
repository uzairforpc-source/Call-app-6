import Foundation
import UIKit

@MainActor
extension ActorClient {
    func markMessagesRead() {
        var changed = false
        for msg in smsMessages where msg.direction != "out" {
            let key = Self.threadMatchKey(msg.address)
            guard !key.isEmpty else { continue }
            if msg.timestamp > (lastReadTimestampByThread[key] ?? 0) {
                lastReadTimestampByThread[key] = msg.timestamp
                changed = true
            }
        }
        if changed {
            persistLastReadByThread()
        }
        if !manuallyUnreadThreadKeys.isEmpty {
            manuallyUnreadThreadKeys.removeAll()
            persistManuallyUnreadThreads()
        }
        recomputeUnreadMessagesCount()
    }

    func markRecentsSeen() {
        missedCallsCount = 0
        syncAppBadge()
    }

    func sendSms(
        to rawNumber: String,
        body: String,
        simSlot: Int? = nil,
        existingRequestId: String? = nil,
        replacingEntryId: String? = nil,
        replacingRequestId: String? = nil
    ) {
        let cleaned = EmergencyGuard.sanitizeSmsRecipient(rawNumber)
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !trimmedBody.isEmpty else { return }
        let slot = simSlot ?? selectedSimSlot
        let reqId = existingRequestId ?? UUID().uuidString
        let connected = connectionState == .connected

        smsMutationEpoch &+= 1
        if let replaceId = replacingEntryId, !replaceId.isEmpty {
            smsMessages.removeAll { msg in
                msg.id == replaceId ||
                (replacingRequestId != nil && !replacingRequestId!.isEmpty && msg.requestId == replacingRequestId)
            }
        }

        let optimistic = SmsMessageEntry(
            id: "out-\(reqId)",
            address: cleaned,
            body: trimmedBody,
            direction: "out",
            timestamp: Int64(Date().timeIntervalSince1970 * 1000),
            simSlot: slot,
            status: connected ? "sending" : "failed",
            error: connected ? nil : "Offline — tap Retry when connected",
            requestId: reqId
        )
        upsertSms(optimistic)

        guard connected else {
            errorBanner = "Not connected. Message saved with Retry."
            NotificationHelper.shared.notifySmsFailed(recipient: contactName(for: cleaned) ?? cleaned)
            return
        }
        sendEnvelope(
            SignalingEnvelope(
                type: "SEND_SMS",
                deviceId: deviceId,
                simSlot: slot,
                requestId: reqId,
                to: cleaned,
                body: trimmedBody
            )
        )
    }

    func retrySms(_ entry: SmsMessageEntry) {
        // Use a brand-new requestId so delayed Android failure broadcasts from an
        // earlier attempt cannot flip the retried message back to failed/red.
        sendSms(
            to: entry.address,
            body: entry.body,
            simSlot: entry.simSlot,
            existingRequestId: nil,
            replacingEntryId: entry.id,
            replacingRequestId: entry.requestId
        )
    }

    nonisolated private static func smsFingerprintMatches(_ a: SmsMessageEntry, _ b: SmsMessageEntry) -> Bool {
        guard a.direction == b.direction else { return false }
        let keyA = phoneMatchKey(a.address)
        let keyB = phoneMatchKey(b.address)
        let addrMatch = (!keyA.isEmpty && keyA == keyB) ||
            a.address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ==
            b.address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard addrMatch else { return false }
        let bodyA = a.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let bodyB = b.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard bodyA == bodyB else { return false }
        return abs(a.timestamp - b.timestamp) < 120_000
    }

    nonisolated private static func smsBucketKey(_ entry: SmsMessageEntry) -> String {
        let key = phoneMatchKey(entry.address)
        let addrKey = key.isEmpty ? entry.address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : key
        let bodyKey = entry.body.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(entry.direction)|\(addrKey)|\(bodyKey)"
    }

    nonisolated private static func isCanonicalSmsId(_ id: String) -> Bool {
        id.hasPrefix("sms-")
    }

    nonisolated private static func smsTimeBucket(_ timestamp: Int64) -> Int64 {
        timestamp / 120_000
    }

    nonisolated static func smsSeenLookupKeys(for entry: SmsMessageEntry) -> (id: String, bucket: String, prevBucket: String, nextBucket: String) {
        let bKey = smsBucketKey(entry)
        let tb = smsTimeBucket(entry.timestamp)
        return (entry.id, "\(bKey)|\(tb)", "\(bKey)|\(tb - 1)", "\(bKey)|\(tb + 1)")
    }

    nonisolated private static func isSmsSeen(_ entry: SmsMessageEntry, in seenSet: Set<String>) -> Bool {
        let keys = smsSeenLookupKeys(for: entry)
        return seenSet.contains(keys.id) ||
            seenSet.contains(keys.bucket) ||
            seenSet.contains(keys.prevBucket) ||
            seenSet.contains(keys.nextBucket)
    }

    func recordSeenSms(_ entry: SmsMessageEntry) {
        let keys = Self.smsSeenLookupKeys(for: entry)
        var changed = false
        if seenSmsKeys.insert(keys.id).inserted {
            seenSmsKeyOrder.append(keys.id)
            changed = true
        }
        if seenSmsKeys.insert(keys.bucket).inserted {
            seenSmsKeyOrder.append(keys.bucket)
            changed = true
        }
        if seenSmsKeyOrder.count > 4000 {
            seenSmsKeyOrder.removeFirst(seenSmsKeyOrder.count - 4000)
            seenSmsKeys = Set(seenSmsKeyOrder)
            changed = true
        }
        if changed {
            persistSeenSmsKeys()
        }
    }

    private func persistSeenSmsKeys() {
        let snapshot = seenSmsKeyOrder
        seenSmsPersistTask?.cancel()
        seenSmsPersistTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            UserDefaults.standard.set(snapshot, forKey: Keys.seenSmsKeys)
        }
    }

    @discardableResult
    func upsertSms(_ entry: SmsMessageEntry) -> Bool {
        smsMutationEpoch &+= 1
        if let idx = smsMessages.firstIndex(where: { $0.id == entry.id }) {
            let existing = smsMessages[idx]
            var resolved = entry
            if existing.status == "delivered" && resolved.status == "sent" {
                resolved.status = "delivered"
                resolved.error = nil
            } else if resolved.status == "sent" || resolved.status == "delivered" || resolved.status == "sending" {
                resolved.error = nil
            }
            smsMessages[idx] = resolved
            smsMessages.sort(by: Self.smsOrderLess)
            persistSms()
            rebuildSmsCachesInBackground()
            return false
        }
        if let dupIdx = smsMessages.firstIndex(where: { Self.smsFingerprintMatches($0, entry) }) {
            let existing = smsMessages[dupIdx]
            // Prefer canonical Android DB rows ("sms-...") over temporary "in-"/"out-" rows,
            // and never keep a stale failed status when a retried update succeeded.
            if Self.isCanonicalSmsId(entry.id) || !Self.isCanonicalSmsId(existing.id) {
                var resolved = entry
                if existing.status == "delivered" && resolved.status == "sent" {
                    resolved.status = "delivered"
                    resolved.error = nil
                } else if resolved.status == "sent" || resolved.status == "delivered" || resolved.status == "sending" {
                    resolved.error = nil
                }
                smsMessages[dupIdx] = resolved
            } else if existing.status == "failed" && entry.status != "failed" {
                smsMessages[dupIdx].status = entry.status
                smsMessages[dupIdx].error = (entry.status == "sent" || entry.status == "delivered" || entry.status == "sending") ? nil : entry.error
            }
            smsMessages.sort(by: Self.smsOrderLess)
            persistSms()
            rebuildSmsCachesInBackground()
            return false
        }
        smsMessages.append(entry)
        smsMessages.sort(by: Self.smsOrderLess)
        persistSms()
        rebuildSmsCachesInBackground()
        return true
    }

    func mergeSmsHistory(_ incoming: [SmsMessageEntry], retryCount: Int = 0) {
        // O(N) hash-bucketed merge keeps UI completely fluent even with 1500+ messages
        let mergeStartEpoch = smsMutationEpoch
        let current = smsMessages
        let wasEverSynced = hasEverSyncedSms
        let seenSetSnapshot = seenSmsKeys
        let seenOrderSnapshot = seenSmsKeyOrder
        Task.detached(priority: .utility) { [weak self] in
            var merged: [SmsMessageEntry] = []
            merged.reserveCapacity(incoming.count + current.count / 4)
            var indexById: [String: Int] = [:]
            var buckets: [String: [Int]] = [:]

            // Pre-index existing messages to detect truly missed incoming texts (even if read on Android)
            var existingIds: Set<String> = []
            var existingBuckets: [String: [Int64]] = [:]
            for existing in current {
                existingIds.insert(existing.id)
                let bKey = Self.smsBucketKey(existing)
                existingBuckets[bKey, default: []].append(existing.timestamp)
            }

            var updatedSeenSet = seenSetSnapshot
            var updatedSeenOrder = seenOrderSnapshot
            var missedIncoming: [SmsMessageEntry] = []

            func markSeen(_ item: SmsMessageEntry) {
                let keys = Self.smsSeenLookupKeys(for: item)
                if updatedSeenSet.insert(keys.id).inserted {
                    updatedSeenOrder.append(keys.id)
                }
                if updatedSeenSet.insert(keys.bucket).inserted {
                    updatedSeenOrder.append(keys.bucket)
                }
            }

            for item in incoming {
                if wasEverSynced && item.direction == "in" && !Self.isSmsSeen(item, in: updatedSeenSet) {
                    let bKey = Self.smsBucketKey(item)
                    let alreadyLocal = existingIds.contains(item.id) ||
                        (existingBuckets[bKey]?.contains(where: { abs($0 - item.timestamp) < 120_000 }) == true)
                    if !alreadyLocal {
                        missedIncoming.append(item)
                    }
                }
                markSeen(item)
            }
            for existing in current {
                markSeen(existing)
            }
            if updatedSeenOrder.count > 4000 {
                updatedSeenOrder.removeFirst(updatedSeenOrder.count - 4000)
                updatedSeenSet = Set(updatedSeenOrder)
            }

            func insertOrUpdate(_ item: SmsMessageEntry, preserveFailed: Bool) {
                if let existingIdx = indexById[item.id] {
                    if !preserveFailed {
                        if Self.isCanonicalSmsId(item.id) || !Self.isCanonicalSmsId(merged[existingIdx].id) {
                            merged[existingIdx] = item
                        }
                    } else if item.status == "failed" && merged[existingIdx].status == "sending" {
                        merged[existingIdx] = item
                    }
                    return
                }
                let bKey = Self.smsBucketKey(item)
                if let candidateIndices = buckets[bKey] {
                    for idx in candidateIndices {
                        if abs(merged[idx].timestamp - item.timestamp) < 120_000 {
                            if !preserveFailed {
                                if Self.isCanonicalSmsId(item.id) || !Self.isCanonicalSmsId(merged[idx].id) {
                                    indexById.removeValue(forKey: merged[idx].id)
                                    merged[idx] = item
                                    indexById[item.id] = idx
                                }
                            } else if item.status == "failed" && merged[idx].status == "sending" {
                                indexById.removeValue(forKey: merged[idx].id)
                                merged[idx] = item
                                indexById[item.id] = idx
                            }
                            return
                        }
                    }
                }
                let newIdx = merged.count
                merged.append(item)
                indexById[item.id] = newIdx
                buckets[bKey, default: []].append(newIdx)
            }

            for item in incoming {
                insertOrUpdate(item, preserveFailed: false)
            }
            for existing in current {
                insertOrUpdate(existing, preserveFailed: true)
            }
            merged.sort(by: Self.smsOrderLess)
            missedIncoming.sort(by: Self.smsOrderLess)
            let trimmed = Array(merged.suffix(1500))
            let encoded = try? JSONEncoder().encode(trimmed)

            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.smsMutationEpoch != mergeStartEpoch && retryCount < 3 {
                    self.mergeSmsHistory(incoming, retryCount: retryCount + 1)
                    return
                }
                if let encoded {
                    SmsLocalStore.saveEncoded(encoded)
                    UserDefaults.standard.removeObject(forKey: Keys.sms)
                }
                UserDefaults.standard.set(true, forKey: Keys.hasEverSyncedSms)
                UserDefaults.standard.set(updatedSeenOrder, forKey: Keys.seenSmsKeys)

                let oldById = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
                let liveIds = Set(self.smsMessages.map(\.id))
                let arrivedDuringMerge = self.smsMessages.filter { live in
                    guard let prev = oldById[live.id] else { return true }
                    return prev.status != live.status || prev.timestamp != live.timestamp || prev.error != live.error
                }
                self.seenSmsKeys = updatedSeenSet
                self.seenSmsKeyOrder = updatedSeenOrder
                self.hasEverSyncedSms = true
                self.smsMessages = trimmed.filter { oldById[$0.id] == nil || liveIds.contains($0.id) }
                if let maxTs = trimmed.map(\.timestamp).max() {
                    self.updateSmsSyncCursor(maxTs)
                }
                for live in arrivedDuringMerge {
                    _ = self.upsertSms(live)
                    self.recordSeenSms(live)
                }

                // Alert & mark unread for any messages received while iPhone was disconnected
                // (even if those messages were already read on Android).
                if !missedIncoming.isEmpty {
                    let newlyMissed = missedIncoming.filter { missed in
                        !arrivedDuringMerge.contains(where: { Self.smsFingerprintMatches($0, missed) })
                    }
                    if !newlyMissed.isEmpty {
                        // Keep messages in the currently open thread marked read; leave all others unread until viewed
                        let activeKey = self.activeThreadKey ?? ""
                        var unreadFlagsChanged = false
                        var readCursorChanged = false
                        for msg in newlyMissed {
                            let key = Self.threadMatchKey(msg.address)
                            guard !key.isEmpty else { continue }
                            if !activeKey.isEmpty && key == activeKey {
                                if msg.timestamp > (self.lastReadTimestampByThread[key] ?? 0) {
                                    self.lastReadTimestampByThread[key] = msg.timestamp
                                    readCursorChanged = true
                                }
                            } else if (self.lastReadTimestampByThread[key] ?? 0) >= msg.timestamp {
                                // Clock skew or prior read cursor must never swallow a brand-new incoming SMS.
                                if self.manuallyUnreadThreadKeys.insert(key).inserted {
                                    unreadFlagsChanged = true
                                }
                            }
                        }
                        if readCursorChanged {
                            self.persistLastReadByThread()
                        }
                        if unreadFlagsChanged {
                            self.persistManuallyUnreadThreads()
                        }
                        self.recomputeUnreadMessagesCount()
                        let unlockedMissed = newlyMissed.filter { !self.isThreadLocked(address: $0.address) }
                        let lockedMissed = newlyMissed.filter { self.isThreadLocked(address: $0.address) }
                        var newestOtp: DetectedOtp? = nil
                        for msg in unlockedMissed.reversed() {
                            if let code = OtpExtractor.extractCode(from: msg.body, sender: msg.address) {
                                let brand = OtpExtractor.brandName(for: msg.address, body: msg.body)
                                let otp = DetectedOtp(
                                    id: "otp-\(msg.timestamp)-\(code)",
                                    code: code,
                                    brand: brand,
                                    sender: msg.address,
                                    timestamp: msg.timestamp,
                                    copiedAutomatically: self.autoCopyOtp
                                )
                                if newestOtp == nil {
                                    newestOtp = otp
                                    if self.autoCopyOtp {
                                        UIPasteboard.general.string = code
                                    }
                                    self.latestOtp = otp
                                }
                            }
                        }
                        let badge = self.currentBadgeCount
                        let notifyBatch: [SmsMessageEntry]
                        if unlockedMissed.count > 5 {
                            notifyBatch = Array(unlockedMissed.suffix(4))
                            if let latest = unlockedMissed.last {
                                let latestSender = self.contactName(for: latest.address) ?? latest.address
                                NotificationHelper.shared.notifyMissedSmsSummary(
                                    count: unlockedMissed.count,
                                    latestSender: latestSender,
                                    badgeCount: badge,
                                    smsTonePreset: self.smsTonePreset
                                )
                            }
                        } else {
                            notifyBatch = unlockedMissed
                        }
                        for msg in notifyBatch {
                            let senderDisplay = self.contactName(for: msg.address) ?? msg.address
                            let msgOtp: DetectedOtp? = OtpExtractor.extractCode(from: msg.body, sender: msg.address).map { code in
                                DetectedOtp(
                                    id: "otp-\(msg.timestamp)-\(code)",
                                    code: code,
                                    brand: OtpExtractor.brandName(for: msg.address, body: msg.body),
                                    sender: msg.address,
                                    timestamp: msg.timestamp,
                                    copiedAutomatically: self.autoCopyOtp
                                )
                            }
                            NotificationHelper.shared.notifySms(
                                senderDisplay: senderDisplay,
                                senderAddress: msg.address,
                                body: msg.body,
                                simSlot: msg.simSlot,
                                badgeCount: badge,
                                otp: msgOtp,
                                smsTonePreset: self.smsTonePreset,
                                isLocked: false
                            )
                        }
                        if let latestLocked = lockedMissed.last {
                            NotificationHelper.shared.notifySms(
                                senderDisplay: "Locked Chat",
                                senderAddress: latestLocked.address,
                                body: "",
                                simSlot: latestLocked.simSlot,
                                badgeCount: badge,
                                otp: nil,
                                smsTonePreset: self.smsTonePreset,
                                isLocked: true
                            )
                        }
                    }
                }
                self.syncWidgetSnapshot()
                self.rebuildSmsCachesInBackground()
            }
        }
    }

    nonisolated static func canonicalSmsNumericId(_ id: String) -> Int64? {
        guard id.hasPrefix("sms-") else { return nil }
        return Int64(id.dropFirst(4))
    }

    nonisolated static func smsOrderLess(_ a: SmsMessageEntry, _ b: SmsMessageEntry) -> Bool {
        if a.timestamp != b.timestamp {
            return a.timestamp < b.timestamp
        }
        let numA = canonicalSmsNumericId(a.id)
        let numB = canonicalSmsNumericId(b.id)
        if let na = numA, let nb = numB, na != nb {
            return na < nb
        }
        if (numA != nil) != (numB != nil) {
            return numA != nil
        }
        if a.id != b.id {
            return a.id < b.id
        }
        return a.direction < b.direction
    }

    nonisolated private static func normalizeQuoteMatchText(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func rebuildSmsCachesInBackground(immediate: Bool = false) {
        smsCacheEpoch &+= 1
        let epoch = smsCacheEpoch
        let snapshot = smsMessages
        smsCacheTask?.cancel()
        smsCacheTask = Task.detached(priority: .utility) { [weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: 25_000_000)
                guard !Task.isCancelled else { return }
            }

            var grouped: [String: [SmsMessageEntry]] = [:]
            grouped.reserveCapacity(max(1, snapshot.count / 8))
            for msg in snapshot {
                let key = Self.threadMatchKey(msg.address)
                guard !key.isEmpty else { continue }
                grouped[key, default: []].append(msg)
            }

            var parsedQuotes: [String: ParsedQuotedSms] = [:]
            var quotedOrigins: [String: QuotedOriginRef] = [:]

            for (key, rawThread) in grouped {
                guard !Task.isCancelled else { return }
                let sortedThread = rawThread.sorted(by: Self.smsOrderLess)
                grouped[key] = sortedThread

                // Build plain-text lookup so non-italic curly-quoted messages (Urdu/Arabic/numbers/emoji)
                // are only classified as replies when they actually match another message in the thread.
                var normalizedCandidates: [(msg: SmsMessageEntry, plain: String, decoded: String)] = []
                normalizedCandidates.reserveCapacity(sortedThread.count)
                var knownTexts = Set<String>()
                knownTexts.reserveCapacity(sortedThread.count * 2)

                for msg in sortedThread {
                    let norm = Self.normalizeQuoteMatchText(msg.body)
                    let decoded = SmsReplyFormatter.fromUnicodeItalic(norm)
                    let quickPlain = SmsReplyFormatter.parseQuotedSmsBody(norm)?.reply ?? norm
                    normalizedCandidates.append((msg: msg, plain: quickPlain, decoded: decoded))
                    if !quickPlain.isEmpty { knownTexts.insert(quickPlain) }
                    if !decoded.isEmpty { knownTexts.insert(decoded) }
                }

                for (index, item) in normalizedCandidates.enumerated() {
                    guard let parsed = SmsReplyFormatter.parseQuotedSmsBody(item.msg.body, knownOriginTexts: knownTexts) else {
                        continue
                    }
                    parsedQuotes[item.msg.id] = parsed
                    let target = Self.normalizeQuoteMatchText(parsed.quote)
                    guard !target.isEmpty else { continue }

                    var matchedOrigin: SmsMessageEntry? = nil
                    // 1. Prefer the nearest earlier message in the thread.
                    if index > 0 {
                        for j in stride(from: index - 1, through: 0, by: -1) {
                            let cand = normalizedCandidates[j]
                            if cand.plain == target || cand.decoded == target {
                                matchedOrigin = cand.msg
                                break
                            }
                        }
                    }
                    // 2. Fallback: tolerate slightly skewed/swapped carrier timestamps within ±120s.
                    if matchedOrigin == nil {
                        let refTs = item.msg.timestamp
                        var bestDelta: Int64 = Int64.max
                        for j in 0..<normalizedCandidates.count where j != index {
                            let cand = normalizedCandidates[j]
                            let delta = abs(cand.msg.timestamp - refTs)
                            if delta <= 120_000 && delta < bestDelta && (cand.plain == target || cand.decoded == target) {
                                bestDelta = delta
                                matchedOrigin = cand.msg
                            }
                        }
                    }
                    if let origin = matchedOrigin {
                        quotedOrigins[item.msg.id] = QuotedOriginRef(
                            id: origin.id,
                            direction: origin.direction,
                            address: origin.address
                        )
                    }
                }
            }

            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.smsCacheEpoch == epoch else { return }
                self.threadsByKey = grouped
                self.parsedQuotesById = parsedQuotes
                self.quotedOriginById = quotedOrigins
            }
        }
    }

    func cachedPlainPreview(for msg: SmsMessageEntry) -> String {
        if let parsed = parsedQuotesById[msg.id] {
            return parsed.reply
        }
        return msg.body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func persistSms() {
        let trimmed = Array(smsMessages.suffix(1500))
        smsPersistTask?.cancel()
        smsPersistTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            if SmsLocalStore.save(trimmed) {
                UserDefaults.standard.removeObject(forKey: Keys.sms)
            }
        }
        syncWidgetSnapshot()
    }

}
