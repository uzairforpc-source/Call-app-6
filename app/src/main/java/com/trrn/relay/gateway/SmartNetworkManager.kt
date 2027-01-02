package com.trrn.relay.gateway

import android.content.Context
import android.net.wifi.WifiManager
import com.trrn.relay.data.AppPreferences
import com.trrn.relay.protocol.WifiNetworkEntry
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * True-Bond Hotspot & Wi-Fi Bridge Manager (Root):
 * 1. Keeps Android SoftAP hotspot ALWAYS ON so the iPhone stays bonded over the lowest-latency link.
 * 2. Locks Hotspot to 2.4 GHz for reliable, lower-drop call audio and rock-solid STA+AP concurrency.
 * 3. Never turns Wi-Fi OFF because the iPhone is on Hotspot, and never turns Hotspot OFF when
 *    Android connects to an external Wi-Fi network.
 * 4. Scans, connects, and disconnects Android's external Wi-Fi via root and keeps NAT/tethering
 *    forwarding active: shares Wi-Fi when connected, otherwise shares Mobile Data strictly when ON.
 */
class SmartNetworkManager(
    private val context: Context,
    private val prefs: AppPreferences,
    private val isActorConnected: () -> Boolean,
    private val isConnectedViaHotspot: () -> Boolean = { false },
    private val isInActiveCall: () -> Boolean = { false },
    private val onStatusChanged: (String) -> Unit,
    private val onLog: (String) -> Unit
) {
    private val wifiManager = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private var monitorJob: Job? = null
    private val hotspotActive = AtomicBoolean(false)
    private val callIsolationActive = AtomicBoolean(false)
    private val lowLatencyRunning = AtomicBoolean(false)
    @Volatile private var activeHotspotBand: String = "2.4ghz"
    @Volatile private var preferredHotspotBand: String = "2.4ghz"
    private var lastHotspotRetryMs = 0L
    private var lastBridgeCheckMs = 0L
    private var softApTimeoutDisabled = false
    @Volatile private var cachedRootSsid: String? = null
    @Volatile private var lastSsidNetworkEpoch: Int = -1
    @Volatile private var lastRootSsidCheckMs: Long = 0L
    @Volatile private var lastCredReadMs: Long = 0L
    @Volatile private var cachedHotspotCreds: Pair<String, String>? = null
    private val wakeSignal = AtomicBoolean(false)
    private val networkEpoch = AtomicInteger(0)
    @Volatile private var lastDataBandSwitchAttemptMs: Long = 0L
    @Volatile private var lastBandConfigWritten: String = ""

    fun onNetworkChanged() {
        networkEpoch.incrementAndGet()
        cachedRootSsid = null
        lastRootSsidCheckMs = 0L
        if (!callIsolationActive.get()) {
            wakeSignal.set(true)
        }
    }

    /**
     * Enables/disables Call-Only Hotspot Isolation:
     * - When active (DIALING/RINGING/ACTIVE), blocks forwarded Wi-Fi and mobile-data packets
     *   crossing Hotspot interfaces via a dedicated TRRN_CALL_ISO FORWARD chain so the Hotspot
     *   link stays a dedicated plain voice-call channel with zero background data interruption.
     * - Local Hotspot WebSocket (:47800), UDP audio (:47804), and Android VoLTE/IMS stay untouched.
     * - When inactive, removes TRRN_CALL_ISO and restores normal Wi-Fi / Mobile Data sharing.
     */
    fun setCallIsolationActive(active: Boolean, detached: Boolean = false) {
        val changed = callIsolationActive.compareAndSet(!active, active)
        if (!changed && !active) return
        if (!RootShell.hasRoot()) return
        val action = {
            if (active) {
                applyCallIsolationRules(true)
                if (changed) {
                    onLog("Call-Only Hotspot mode ON — Wi-Fi & mobile data forwarding paused for clean call audio.")
                }
                updateStatus("Plain Call Mode (data/Wi-Fi forwarding paused)")
            } else {
                applyCallIsolationRules(false)
                ensureInternetBridgeRules()
                if (changed) {
                    onLog("Call ended — restored Hotspot internet sharing.")
                }
            }
            wakeSignal.set(true)
        }
        if (detached) {
            Thread({ runCatching { action() } }, "SimpleCall-IsoReset").start()
        } else if (changed) {
            Thread({ runCatching { action() } }, "SimpleCall-CallIso").start()
        }
    }

    fun onCallEnded() {
        setCallIsolationActive(false)
    }

    fun onActorDisconnected() {
        lastHotspotRetryMs = 0L
        wakeSignal.set(true)
    }

    /**
     * Triggered by WIFI_AP_STATE_CHANGED (DISABLED/FAILED) / TETHER_STATE_CHANGED whenever the user
     * or OS turns Hotspot off manually. Preserves HOTSPOT_RETRY_COOLDOWN_MS to avoid retry storms
     * and races with intentional teardown / 2.4 GHz band switching.
     */
    fun onHotspotTurnedOffExternally() {
        hotspotActive.set(false)
        onLog("Hotspot turned off externally — scheduling always-on Hotspot restore.")
        updateStatus("Restoring Hotspot ON...")
        wakeSignal.set(true)
    }

    fun ensureLowLatencyWifiNow() {
        if (!RootShell.hasRoot()) return
        if (!lowLatencyRunning.compareAndSet(false, true)) return
        Thread({
            try {
                runCatching { disableWifiPowerSave(forceLowLatency = true) }
            } finally {
                lowLatencyRunning.set(false)
            }
        }, "SimpleCall-WifiLowLat").start()
    }

    fun forceHotspotForUser(reason: String = "Volume button") {
        lastHotspotRetryMs = 0L
        onLog("$reason — ensuring always-on Hotspot is active (${preferredHotspotBand.uppercase()} preferred).")
        updateStatus("Ensuring Hotspot ON (${preferredHotspotBand.uppercase()})...")
        wakeSignal.set(true)
    }

    @Volatile
    var currentStatusNote: String = "True-Bond Hotspot ready"
        private set

    fun isFallbackHotspotActive(): Boolean = hotspotActive.get()

    fun getActiveHotspotBand(): String {
        if (!ActualChecklistHelper.isHotspotActive()) return "off"
        if (callIsolationActive.get()) return activeHotspotBand
        val detected = detectActiveHotspotBand()
        if (detected.isNotBlank()) {
            activeHotspotBand = detected
        }
        return activeHotspotBand
    }

    fun getPreferredHotspotBand(): String = preferredHotspotBand

    fun setPreferredHotspotBand(@Suppress("UNUSED_PARAMETER") band: String) {
        preferredHotspotBand = "2.4ghz"
        lastDataBandSwitchAttemptMs = 0L
        lastBandConfigWritten = ""
        lastHotspotRetryMs = 0L
        wakeSignal.set(true)
    }

    private fun isMobileDataEnabledQuick(): Boolean {
        return runCatching {
            val subId = android.telephony.SubscriptionManager.getDefaultDataSubscriptionId()
            if (subId != android.telephony.SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                val tm = context.getSystemService(android.telephony.TelephonyManager::class.java)
                    ?.createForSubscriptionId(subId)
                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O && tm != null) {
                    return@runCatching tm.isDataEnabled
                }
                val bySub = android.provider.Settings.Global.getInt(context.contentResolver, "mobile_data$subId", -1)
                if (bySub == 0 || bySub == 1) return@runCatching bySub == 1
            }
            android.provider.Settings.Global.getInt(context.contentResolver, "mobile_data", 0) == 1
        }.getOrDefault(false)
    }

    fun getInternetSource(): String {
        val wifiSsid = readCurrentWifiSsid()
        if (!wifiSsid.isNullOrBlank() && wifiManager?.isWifiEnabled == true) {
            return "wifi"
        }
        return if (isMobileDataEnabledQuick()) "mobile_data" else "none"
    }

    fun getEffectiveHotspotCredentials(forceRefresh: Boolean = false): Pair<String, String> {
        val now = System.currentTimeMillis()
        val cached = cachedHotspotCreds
        if (!forceRefresh && cached != null && now - lastCredReadMs < 60_000L) {
            return cached
        }
        lastCredReadMs = now
        val savedSsid = prefs.getHotspotSsid()
        val savedPass = prefs.getHotspotPassword()
        val fromSystem = readSystemHotspotCredentials()
        val result = if (fromSystem != null && fromSystem.first.isNotBlank()) {
            if (fromSystem.first != savedSsid || fromSystem.second != savedPass) {
                prefs.setHotspotSsid(fromSystem.first)
                if (fromSystem.second.isNotBlank()) {
                    prefs.setHotspotPassword(fromSystem.second)
                }
            }
            fromSystem
        } else {
            savedSsid to savedPass
        }
        cachedHotspotCreds = result
        return result
    }

    fun scanWifiNetworks(): List<WifiNetworkEntry> {
        if (!RootShell.hasRoot()) return emptyList()
        if (wifiManager?.isWifiEnabled != true) {
            return emptyList()
        }
        return runCatching {
            val currentSsid = readCurrentWifiSsid().orEmpty()
            val savedSet = readSavedWifiSsids().map { it.lowercase() }.toSet()
            runSu("cmd wifi start-scan 2>/dev/null || true")
            runCatching { Thread.sleep(1_100L) }
            val raw = runSu("cmd wifi list-scan-results 2>/dev/null || true")
            val bySsid = LinkedHashMap<String, WifiNetworkEntry>()
            for (line in raw.lines()) {
                val trimmed = line.trim()
                if (trimmed.isEmpty() || trimmed.startsWith("BSSID") || trimmed.startsWith("-----")) continue
                // Format: BSSID   Frequency   RSSI   Age(sec)   SSID   Flags
                val m = Regex("""^([0-9a-fA-F:]{17})\s+(\d+)\s+(-?\d+)\s+[\d.]+\s+(.*?)(?:\s+(\[(?:[^\]]*)\].*))?$""").find(trimmed)
                if (m != null) {
                    val freq = m.groupValues[2].toIntOrNull() ?: 0
                    val rssi = m.groupValues[3].toIntOrNull() ?: -100
                    val ssid = m.groupValues[4].trim().removeSurrounding("\"")
                    val flags = m.groupValues[5].uppercase()
                    if (ssid.isBlank() || ssid.equals("<unknown ssid>", true)) continue
                    val securityType = when {
                        flags.contains("SAE") || flags.contains("WPA3") -> "wpa3"
                        flags.contains("WPA") || flags.contains("PSK") || flags.contains("WEP") -> "wpa2"
                        else -> "open"
                    }
                    val bars = rssiToBars(rssi)
                    val entry = WifiNetworkEntry(
                        ssid = ssid,
                        signalLevel = bars,
                        rssi = rssi,
                        secured = securityType != "open",
                        securityType = securityType,
                        connected = currentSsid.isNotBlank() && ssid.equals(currentSsid, ignoreCase = true),
                        saved = savedSet.contains(ssid.lowercase()),
                        frequencyMhz = freq
                    )
                    val existing = bySsid[ssid.lowercase()]
                    if (existing == null || entry.rssi > existing.rssi) {
                        bySsid[ssid.lowercase()] = entry
                    }
                }
            }
            if (currentSsid.isNotBlank() && !bySsid.containsKey(currentSsid.lowercase())) {
                bySsid[currentSsid.lowercase()] = WifiNetworkEntry(
                    ssid = currentSsid,
                    signalLevel = 4,
                    rssi = -50,
                    secured = true,
                    securityType = "wpa2",
                    connected = true,
                    saved = true,
                    frequencyMhz = 0
                )
            }
            bySsid.values.sortedWith(
                compareByDescending<WifiNetworkEntry> { it.connected }
                    .thenByDescending { it.saved }
                    .thenByDescending { it.rssi }
            ).take(25)
        }.getOrDefault(emptyList())
    }

    fun connectToWifi(ssid: String, password: String?, securityType: String = "wpa2"): Pair<Boolean, String> {
        val cleanSsid = ssid.trim()
        if (cleanSsid.isEmpty()) return false to "Invalid Wi-Fi name."
        if (!RootShell.hasRoot()) return false to "Root permission required to connect Android Wi-Fi."

        ensureWifiEnabledViaRoot()
        runCatching { Thread.sleep(450L) }

        val safeSsid = shQuote(cleanSsid)
        val cleanPass = password?.trim().orEmpty()
        val ok = if (cleanPass.isNotEmpty()) {
            val sec = when (securityType.lowercase()) {
                "wpa3" -> "wpa3"
                "open" -> "open"
                else -> "wpa2"
            }
            val cmd = if (sec == "open") {
                "cmd wifi connect-network $safeSsid open 2>&1"
            } else {
                "cmd wifi connect-network $safeSsid $sec ${shQuote(cleanPass)} 2>&1"
            }
            val res = RootShell.exec(cmd, timeoutMs = 8_000L)
            val trimmedOut = res.output.trim()
            res.ok &&
                !trimmedOut.startsWith("error", ignoreCase = true) &&
                !trimmedOut.startsWith("usage:", ignoreCase = true) &&
                !trimmedOut.contains("failed to connect", ignoreCase = true)
        } else {
            forceConnectSavedOrOpenWifiViaRoot(cleanSsid)
        }

        if (!ok) {
            return false to "Could not connect to $cleanSsid. Check password and try again."
        }

        // Wait briefly for association, then verify Hotspot bond stayed alive and refresh bridge NAT.
        var connected = false
        for (i in 0 until 6) {
            runCatching { Thread.sleep(500L) }
            onNetworkChanged()
            val cur = readCurrentWifiSsid()
            if (!cur.isNullOrBlank() && cur.equals(cleanSsid, ignoreCase = true)) {
                connected = true
                break
            }
        }

        prefs.rememberSharedWifiSsid(cleanSsid)
        if (!ActualChecklistHelper.isHotspotActive() && !isInActiveCall()) {
            val (hsSsid, hsPass) = getEffectiveHotspotCredentials()
            onLog("Hotspot dropped after joining Wi-Fi $cleanSsid — restoring Hotspot on 2.4 GHz...")
            enableHotspotPrefer5GhzWithFallback(hsSsid, hsPass)
        }
        ensureInternetBridgeRules()
        val bandLabel = getActiveHotspotBand().uppercase()
        return if (connected) {
            true to "Connected Android to $cleanSsid (Hotspot $bandLabel active)."
        } else {
            true to "Connecting Android to $cleanSsid (Hotspot $bandLabel active)."
        }
    }

    fun disconnectWifi(): Pair<Boolean, String> {
        if (!RootShell.hasRoot()) return false to "Root permission required."
        runSu("cmd wifi disconnect 2>/dev/null || wpa_cli -i wlan0 disconnect 2>/dev/null || true")
        cachedRootSsid = null
        onNetworkChanged()
        ensureInternetBridgeRules()
        return true to "Disconnected Android Wi-Fi (Hotspot stays ON)."
    }

    fun start(scope: CoroutineScope) {
        if (monitorJob?.isActive == true) return
        monitorJob = scope.launch(Dispatchers.IO) {
            delay(800L)
            disableOsSoftApTimeout()
            val (initSsid, _) = getEffectiveHotspotCredentials(forceRefresh = true)
            val initialHotspot = ActualChecklistHelper.isHotspotActive()
            hotspotActive.set(initialHotspot)
            if (initialHotspot) {
                activeHotspotBand = detectActiveHotspotBand().ifBlank { "2.4ghz" }
                disableWifiPowerSave(forceLowLatency = isInActiveCall() || isActorConnected())
                ensureInternetBridgeRules()
                updateStatus("True-Bond Hotspot ON ($initSsid · ${activeHotspotBand.uppercase()})")
            }

            while (isActive) {
                wakeSignal.set(false)

                if (!softApTimeoutDisabled) {
                    disableOsSoftApTimeout()
                }

                val now = System.currentTimeMillis()
                val osHotspotNow = ActualChecklistHelper.isHotspotActive()
                hotspotActive.set(osHotspotNow)

                // TRUE-BOND ALWAYS-ON MODEL:
                // Never turn Wi-Fi OFF when connected over Hotspot, never turn Hotspot OFF when Wi-Fi
                // is connected, and always bring Hotspot right back ON even if turned off manually.
                if (osHotspotNow) {
                    // During live calls, skip heavy su polling (dumpsys wifi / iw dev / iptables)
                    // so the serialized root shell and CPU stay free for ultra-low-latency audio.
                    if (callIsolationActive.get() || isInActiveCall()) {
                        sleepInterruptibly(2_000L)
                        continue
                    }
                    val wifiSsid = readCurrentWifiSsid()
                    val (hsSsid, _) = getEffectiveHotspotCredentials()
                    if (now - lastBridgeCheckMs > 18_000L) {
                        lastBridgeCheckMs = now
                        val detectedBand = detectActiveHotspotBand()
                        val band = detectedBand.ifBlank { activeHotspotBand }
                        activeHotspotBand = band
                        reconcileHotspotBandForConnection(wifiSsid, detectedBand, now)
                        disableWifiPowerSave(forceLowLatency = isInActiveCall() || isActorConnected())
                        ensureInternetBridgeRules()
                    }
                    val srcLabel = if (!wifiSsid.isNullOrBlank()) "Wi-Fi: $wifiSsid" else "Mobile Data / Standby"
                    if (isActorConnected()) {
                        updateStatus("Bonded ($hsSsid · ${activeHotspotBand.uppercase()}) · $srcLabel")
                    } else {
                        updateStatus("Hotspot ON ($hsSsid · ${activeHotspotBand.uppercase()}) · Waiting for iPhone")
                    }
                    sleepInterruptibly(3_000L)
                    continue
                }

                // Hotspot is OFF (manual toggle, OS timeout, or driver reset) — restore immediately
                // even during a call so the iPhone relay link reconnects without waiting.
                if (now - lastHotspotRetryMs > HOTSPOT_RETRY_COOLDOWN_MS) {
                    val (hsSsid, hsPass) = getEffectiveHotspotCredentials()
                    onLog("True-Bond: Hotspot is OFF — restoring always-on Hotspot ($hsSsid, 2.4 GHz)...")
                    updateStatus("Restoring Hotspot ($hsSsid)...")
                    val ok = enableHotspotPrefer5GhzWithFallback(hsSsid, hsPass)
                    lastHotspotRetryMs = System.currentTimeMillis()
                    if (ok) {
                        hotspotActive.set(true)
                        disableWifiPowerSave(forceLowLatency = isInActiveCall() || isActorConnected())
                        if (callIsolationActive.get()) {
                            applyCallIsolationRules(true)
                        } else {
                            ensureInternetBridgeRules()
                        }
                        updateStatus("Hotspot ON ($hsSsid · ${activeHotspotBand.uppercase()})")
                    } else {
                        updateStatus("Retrying Hotspot ON ($hsSsid)...")
                    }
                }

                sleepInterruptibly(1_500L)
            }
        }
    }

    fun stop() {
        monitorJob?.cancel()
        monitorJob = null
        if (callIsolationActive.compareAndSet(true, false)) {
            Thread({ runCatching { applyCallIsolationRules(false) } }, "SimpleCall-IsoStop").start()
        }
    }

    private suspend fun sleepInterruptibly(totalMs: Long) {
        var elapsed = 0L
        while (elapsed < totalMs && !wakeSignal.get()) {
            val step = minOf(500L, totalMs - elapsed)
            delay(step)
            elapsed += step
        }
    }

    private fun enableHotspotPrefer5GhzWithFallback(ssid: String, password: String): Boolean {
        disableOsSoftApTimeout()
        val ok = tryEnableHotspotOnBand(ssid, password, "2.4")
        if (ok) {
            val actual = detectActiveHotspotBand().ifBlank { "2.4ghz" }
            activeHotspotBand = actual
            onLog("Always-on Hotspot active on ${actual.uppercase()} (2.4 GHz lock).")
            return true
        }
        return false
    }

    private fun tryEnableHotspotOnBand(ssid: String, password: String, @Suppress("UNUSED_PARAMETER") band: String): Boolean {
        val safeSsid = shQuote(ssid)
        val safePass = shQuote(password)
        val cliBand = "2"

        // 1. Root app_process bridge sets SoftApConfiguration band = 2.4 GHz + starts tethering with NAT
        if (TrrnRootBridgeClient.setHotspot(context, true, band = "2.4")) {
            if (waitForHotspotUp("", timeoutMs = 2_000L)) {
                return true
            }
        }

        // 2. Canonical Android 11-15 tethering shell command (preserves NAT upstream Wi-Fi/Cellular bridging)
        val tetherOut = runSu("cmd connectivity start-tethering wifi 2>/dev/null")
        if (waitForHotspotUp(tetherOut, timeoutMs = 1_800L)) {
            return true
        }

        // 3. Explicit SoftAP fallback with requested band (-b 5 or -b 2) when WPA2 passphrase exists
        if (password.length >= 8) {
            val softApOut = runSu("cmd wifi start-softap $safeSsid wpa2 $safePass -b $cliBand 2>/dev/null || cmd wifi start-softap $safeSsid wpa2 $safePass 2>/dev/null")
            if (waitForHotspotUp(softApOut, timeoutMs = 1_800L)) {
                return true
            }
        }
        return false
    }

    private fun reconcileHotspotBandForConnection(@Suppress("UNUSED_PARAMETER") wifiSsid: String?, detectedBand: String, now: Long) {
        if (!RootShell.hasRoot()) return

        if (lastBandConfigWritten != "2.4") {
            if (TrrnRootBridgeClient.setHotspotBandOnly(context, "2.4")) {
                lastBandConfigWritten = "2.4"
            }
        }

        if (detectedBand == "2.4ghz") {
            return
        }

        if (detectedBand == "5ghz" && !isInActiveCall() &&
            now - lastDataBandSwitchAttemptMs >= BAND_SWITCH_COOLDOWN_MS
        ) {
            lastDataBandSwitchAttemptMs = now
            onLog("Switching Hotspot from 5 GHz to locked 2.4 GHz band for stable call audio...")
            switchHotspotToBandSafely("2.4")
        }
    }

    private fun switchHotspotToBandSafely(@Suppress("UNUSED_PARAMETER") targetBand: String): Boolean {
        val ok = TrrnRootBridgeClient.switchHotspotBand(context, "2.4")
        if (ok && waitForHotspotUp("", timeoutMs = 3_500L)) {
            runCatching { Thread.sleep(600L) }
            val actual = detectActiveHotspotBand()
            if (actual.isNotBlank()) {
                activeHotspotBand = actual
            }
            ensureInternetBridgeRules()
            if (actual == "2.4ghz") {
                onLog("Hotspot locked to 2.4 GHz successfully.")
                return true
            }
            if (actual.isNotBlank()) {
                onLog("Hotspot running on ${actual.uppercase()} after 2.4 GHz switch request.")
                return true
            }
        }
        val (hsSsid, hsPass) = getEffectiveHotspotCredentials()
        onLog("2.4 GHz band switch did not complete — restoring Hotspot bond on 2.4 GHz...")
        val restored = enableHotspotPrefer5GhzWithFallback(hsSsid, hsPass)
        if (restored) {
            ensureInternetBridgeRules()
        }
        return restored
    }

    /**
     * Installs or removes the dedicated TRRN_CALL_ISO FORWARD chain so forwarded Wi-Fi and mobile
     * data packets stop crossing Hotspot interfaces during live calls without touching local
     * INPUT/OUTPUT (WebSocket :47800, UDP voice :47804) or Android VoLTE/IMS.
     */
    private fun applyCallIsolationRules(block: Boolean) {
        if (!RootShell.hasRoot()) return
        val cmd = if (block) {
            """
                PROP_SAP=$(getprop ro.vendor.wifi.sap.interface 2>/dev/null)
                PROP_TETH=$(getprop wifi.tethering.interface 2>/dev/null)
                IF_LIST=$(printf '%s\n' ap+ swlan+ softap+ wlan1 "${'$'}PROP_SAP" "${'$'}PROP_TETH" | grep -v '^$' | grep -v '^wlan0$' | sort -u)
                iptables -N TRRN_CALL_ISO 2>/dev/null || iptables -F TRRN_CALL_ISO 2>/dev/null || true
                iptables -C FORWARD -j TRRN_CALL_ISO 2>/dev/null || iptables -I FORWARD 1 -j TRRN_CALL_ISO 2>/dev/null || true
                for I in ${'$'}IF_LIST; do
                  iptables -A TRRN_CALL_ISO -i "${'$'}I" -j DROP 2>/dev/null || true
                  iptables -A TRRN_CALL_ISO -o "${'$'}I" -j DROP 2>/dev/null || true
                done
                if command -v ip6tables >/dev/null 2>&1; then
                  ip6tables -N TRRN_CALL_ISO 2>/dev/null || ip6tables -F TRRN_CALL_ISO 2>/dev/null || true
                  ip6tables -C FORWARD -j TRRN_CALL_ISO 2>/dev/null || ip6tables -I FORWARD 1 -j TRRN_CALL_ISO 2>/dev/null || true
                  for I in ${'$'}IF_LIST; do
                    ip6tables -A TRRN_CALL_ISO -i "${'$'}I" -j DROP 2>/dev/null || true
                    ip6tables -A TRRN_CALL_ISO -o "${'$'}I" -j DROP 2>/dev/null || true
                  done
                fi
            """.trimIndent()
        } else {
            """
                while iptables -D FORWARD -j TRRN_CALL_ISO 2>/dev/null; do :; done
                iptables -F TRRN_CALL_ISO 2>/dev/null || true
                iptables -X TRRN_CALL_ISO 2>/dev/null || true
                if command -v ip6tables >/dev/null 2>&1; then
                  while ip6tables -D FORWARD -j TRRN_CALL_ISO 2>/dev/null; do :; done
                  ip6tables -F TRRN_CALL_ISO 2>/dev/null || true
                  ip6tables -X TRRN_CALL_ISO 2>/dev/null || true
                fi
            """.trimIndent()
        }
        runSu(cmd)
    }

    private fun ensureInternetBridgeRules() {
        if (!RootShell.hasRoot()) return
        if (callIsolationActive.get() || isInActiveCall()) return
        val wifiConnected = !readCurrentWifiSsid().isNullOrBlank() && wifiManager?.isWifiEnabled == true
        val shareMobileData = !wifiConnected && isMobileDataEnabledQuick()
        val mobileNatBlock = if (shareMobileData) {
            """
              for MOB_IF in $(ip -o -4 addr show 2>/dev/null | awk '/inet /{print $2}' | sed 's/@.*//' | grep -E '^(rmnet|ccmni)' | grep -vi 'ims' | sort -u); do
                iptables -t nat -C POSTROUTING -o "${'$'}MOB_IF" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -o "${'$'}MOB_IF" -j MASQUERADE 2>/dev/null || true
              done
            """.trimIndent()
        } else {
            """
              for MOB_IF in $(ip -o -4 addr show 2>/dev/null | awk '/inet /{print $2}' | sed 's/@.*//' | grep -E '^(rmnet|ccmni)' | sort -u); do
                while iptables -t nat -D POSTROUTING -o "${'$'}MOB_IF" -j MASQUERADE 2>/dev/null; do :; done
              done
            """.trimIndent()
        }
        val cmd = """
            echo 1 > /proc/sys/net/ipv4/ip_forward 2>/dev/null || true
            if ! ip -o -4 addr show wlan1 2>/dev/null | grep -q 'inet '; then
              while iptables -D FORWARD -i wlan1 -j ACCEPT 2>/dev/null; do :; done
              while iptables -D FORWARD -o wlan1 -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null; do :; done
            fi
            AP_IF=$(ip -o -4 addr show 2>/dev/null | awk '/inet /{print $2}' | sed 's/@.*//' | grep -E '^(ap[0-9]|ap_br_|swlan|softap)' | head -n1)
            if [ -z "${'$'}AP_IF" ]; then
              PROP_IF=$(getprop ro.vendor.wifi.sap.interface 2>/dev/null)
              [ -z "${'$'}PROP_IF" ] && PROP_IF=$(getprop wifi.tethering.interface 2>/dev/null)
              if [ -n "${'$'}PROP_IF" ] && ip -o -4 addr show "${'$'}PROP_IF" 2>/dev/null | grep -q 'inet '; then
                AP_IF="${'$'}PROP_IF"
              fi
            fi
            if [ -z "${'$'}AP_IF" ] && ip -o -4 addr show wlan1 2>/dev/null | grep -q 'inet '; then
              AP_IF="wlan1"
            fi
            if [ -n "${'$'}AP_IF" ]; then
              iptables -C FORWARD -i "${'$'}AP_IF" -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i "${'$'}AP_IF" -j ACCEPT 2>/dev/null || true
              iptables -C FORWARD -o "${'$'}AP_IF" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -o "${'$'}AP_IF" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || true
              if ip -o -4 addr show wlan0 2>/dev/null | grep -q 'inet '; then
                iptables -t nat -C POSTROUTING -o wlan0 -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -o wlan0 -j MASQUERADE 2>/dev/null || true
              fi
              $mobileNatBlock
            fi
        """.trimIndent()
        runSu(cmd)
    }

    /**
     * Collects a complete read-only Wi-Fi / SoftAP / DBS / STA+AP concurrency compatibility report.
     * Passwords/PSKs are automatically redacted so the report is safe to share.
     */
    fun buildWifiTechDiagnosticsReport(): String {
        val sb = StringBuilder()
        val hasRoot = RootShell.hasRoot()
        fun runDiag(cmd: String, timeoutMs: Long = 10_000L): String {
            if (!hasRoot) return "(root unavailable)"
            val out = RootShell.exec(cmd, timeoutMs = timeoutMs).output.trim()
            return if (out.isEmpty()) "(empty)" else redactSecrets(out)
        }

        val iwListRaw = if (hasRoot) RootShell.exec("which iw >/dev/null 2>&1 && iw list 2>&1 || echo '(iw binary not found)'", timeoutMs = 10_000L).output else "(root unavailable)"
        val iwCombos = Regex("""valid interface combinations:[\s\S]*?(?=\n\t\S|\z)""", RegexOption.IGNORE_CASE)
            .find(iwListRaw)?.value?.trim().orEmpty()
        val maxChannels = Regex("""#channels\s*<=\s*(\d+)""").findAll(iwCombos)
            .mapNotNull { it.groupValues[1].toIntOrNull() }.maxOrNull()
        val supportsApStaCombo = iwCombos.contains("AP", ignoreCase = true) && iwCombos.contains("managed", ignoreCase = true)
        val dumpsysWifiSummary = runDiag(
            "dumpsys wifi 2>/dev/null | grep -iE 'is5GhzBandSupported|is6GhzBandSupported|isBridged|isStaApConcurrency|SoftApCapability|SoftApInfo|mSoftApState|curState=Started|mFrequency|frequency=|sta\\+ap|dbs|concurrency|maxNumberOfClients|supportedFeature|CountryCode' | head -n 120"
        )
        val verdict = when {
            !hasRoot -> "UNKNOWN (root unavailable)"
            maxChannels != null && maxChannels >= 2 && supportsApStaCombo ->
                "LIKELY YES — Kernel reports #channels <= $maxChannels with managed(STA)+AP combination (True 2.4+5 GHz DBS possible!)"
            maxChannels == 1 && supportsApStaCombo ->
                "SINGLE-BAND ONLY — Kernel reports #channels <= 1 with managed(STA)+AP (must share one band/channel; Auto 5->2.4 recommended)"
            iwListRaw.contains("not found", ignoreCase = true) ->
                "NEEDS DUMPSYS CHECK — `iw` binary missing on ROM; check SoftApCapability & vendor driver section below"
            else ->
                "UNCLEAR — Inspect `valid interface combinations`, `dumpsys wifi`, and `dmesg` sections below"
        }

        sb.appendLine("================================================================")
        sb.appendLine("  SIMPLE CALL — WI-FI / HOTSPOT / DBS COMPATIBILITY REPORT")
        sb.appendLine("================================================================")
        sb.appendLine("Generated (UTC ms): ${System.currentTimeMillis()}")
        sb.appendLine("Root Available: $hasRoot")
        sb.appendLine("Active Hotspot Band: ${getActiveHotspotBand().uppercase()}")
        sb.appendLine("Preferred Hotspot Band: ${preferredHotspotBand.uppercase()}")
        sb.appendLine("Connected Wi-Fi SSID: ${readCurrentWifiSsid() ?: "(none)"}")
        sb.appendLine("Internet Source: ${getInternetSource()}")
        sb.appendLine("VERDICT: $verdict")
        sb.appendLine()

        sb.appendLine("--- 1. DEVICE & PLATFORM INFO ---")
        sb.appendLine(runDiag(
            "echo \"model=$(getprop ro.product.model) device=$(getprop ro.product.device) mfr=$(getprop ro.product.manufacturer)\"; " +
                "echo \"platform=$(getprop ro.board.platform) hw=$(getprop ro.hardware) boot_hw=$(getprop ro.boot.hardware)\"; " +
                "echo \"android=$(getprop ro.build.version.release) sdk=$(getprop ro.build.version.sdk) build=$(getprop ro.build.display.id)\"; " +
                "uname -a"
        ))
        sb.appendLine()

        sb.appendLine("--- 2. LIVE INTERFACES, FREQUENCIES & CHANNELS (`iw dev` / `ip`) ---")
        sb.appendLine("[iw dev]")
        sb.appendLine(runDiag("which iw >/dev/null 2>&1 && iw dev 2>&1 || echo '(iw not found)'"))
        sb.appendLine("[ip addr show (wifi/ap/rmnet/ccmni)]")
        sb.appendLine(runDiag("ip -o addr show 2>/dev/null | grep -E 'wlan|ap|swlan|softap|p2p|rmnet|ccmni' || ip -o addr show"))
        sb.appendLine("[ip route show table all (main/default)]")
        sb.appendLine(runDiag("ip route show table main; echo '--- ip rule ---'; ip rule show"))
        sb.appendLine()

        sb.appendLine("--- 3. PHY INTERFACE COMBINATIONS & BANDS (`iw list`) ---")
        sb.appendLine(redactSecrets(iwListRaw).take(22_000))
        sb.appendLine()

        sb.appendLine("--- 4. ANDROID WIFI FRAMEWORK CONCURRENCY & SOFTAP CAPABILITIES ---")
        sb.appendLine(dumpsysWifiSummary)
        sb.appendLine("[cmd wifi status]")
        sb.appendLine(runDiag("cmd wifi status 2>&1"))
        sb.appendLine("[cmd wifi get-country-code / features]")
        sb.appendLine(runDiag("cmd wifi get-country-code 2>&1; cmd wifi get-softap-supported-features 2>&1 || true"))
        sb.appendLine("[WifiConfigStoreSoftAp.xml (REDACTED)]")
        sb.appendLine(runDiag(
            "cat /data/misc/apexdata/com.android.wifi/WifiConfigStoreSoftAp.xml 2>/dev/null || " +
                "cat /data/misc/wifi/WifiConfigStoreSoftAp.xml 2>/dev/null || echo '(not found)'"
        ))
        sb.appendLine()

        sb.appendLine("--- 5. TETHERING, FORWARDING & NAT RULES ---")
        sb.appendLine("ip_forward=${runDiag("cat /proc/sys/net/ipv4/ip_forward 2>/dev/null")}")
        sb.appendLine("[iptables FORWARD]")
        sb.appendLine(runDiag("iptables -L FORWARD -n -v 2>&1 | head -n 40"))
        sb.appendLine("[iptables nat POSTROUTING]")
        sb.appendLine(runDiag("iptables -t nat -L POSTROUTING -n -v 2>&1 | head -n 40"))
        sb.appendLine("[dumpsys tethering (summary)]")
        sb.appendLine(runDiag("dumpsys tethering 2>/dev/null | head -n 100"))
        sb.appendLine()

        sb.appendLine("--- 6. WIFI DRIVER, MODULES, CONSYS & PROPERTIES ---")
        sb.appendLine("[lsmod]")
        sb.appendLine(runDiag("lsmod 2>/dev/null | grep -iE 'wlan|wifi|mt|wmt|conn|bt|cfg80211|mac80211' || lsmod 2>/dev/null | head -n 50"))
        sb.appendLine("[getprop wifi/wlan/consys/dbs/softap]")
        sb.appendLine(runDiag("getprop | grep -iE 'wifi|wlan|softap|tether|consys|mt66|wmt|dbs|sap|ap_band|mediatek\\.wcn|chip' | head -n 140"))
        sb.appendLine("[/vendor/etc/wifi files]")
        sb.appendLine(runDiag("ls -la /vendor/etc/wifi /vendor/firmware/wifi /odm/etc/wifi 2>/dev/null | head -n 80"))
        sb.appendLine("[dmesg wifi/dbs/softap (recent)]")
        sb.appendLine(runDiag("dmesg 2>/dev/null | grep -iE 'wlan|mt66|wmt|consys|softap|ap0|swlan|dbs|scc|mcc|concurrent|5ghz|freq|sap|cfg80211' | tail -n 120"))
        sb.appendLine()

        sb.appendLine("--- 7. SOFTAP / WIFI CONCURRENCY OVERLAY FLAGS (dumpsys wifi full grep) ---")
        sb.appendLine(runDiag(
            "dumpsys wifi 2>/dev/null | grep -iE 'config_wifi|SoftAp|dual_band|multi_ap|bridged|concurrency|dbs|channel|band|allowed|5GHz|2\\.4GHz|WifiChip|IWifi' | head -n 160"
        ))
        sb.appendLine()
        sb.appendLine("--- END OF WI-FI TECH REPORT ---")
        return sb.toString()
    }

    private fun redactSecrets(text: String): String {
        var out = text
        out = Regex("""(<string\s+name="(?:Passphrase|PreSharedKey)">)[^<]*(</string>)""", RegexOption.IGNORE_CASE)
            .replace(out) { "${it.groupValues[1]}[REDACTED]${it.groupValues[2]}" }
        out = Regex("""(?i)(passphrase|presharedkey|password|psk)\s*([=:])\s*"?[^"\n\r,} ]+"?""")
            .replace(out) { "${it.groupValues[1]}${it.groupValues[2]}[REDACTED]" }
        return out
    }

    private fun detectActiveHotspotBand(): String {
        if (!RootShell.hasRoot()) return ""
        // Query SoftApInfoMap specifically so wlan0's STA Frequency is never misread as the hotspot band.
        val softApOut = runSu("dumpsys wifi 2>/dev/null | grep -E 'mCurrentSoftApInfoMap|SoftApInfo\\{' | tail -n 10 || true")
        val softApFreq = Regex("""frequency[=:\s]+(\d{4})""", RegexOption.IGNORE_CASE)
            .findAll(softApOut).lastOrNull()?.groupValues?.getOrNull(1)?.toIntOrNull()
        if (softApFreq != null) {
            return if (softApFreq >= 4900) "5ghz" else "2.4ghz"
        }
        val iwOut = runSu("command -v iw >/dev/null 2>&1 && iw dev 2>/dev/null | grep -A 8 -E 'Interface (ap|swlan|softap)' | head -n 16 || true")
        val iwFreq = Regex("""\((\d{4})\s*MHz\)""", RegexOption.IGNORE_CASE).find(iwOut)?.groupValues?.getOrNull(1)?.toIntOrNull()
        if (iwFreq != null) {
            return if (iwFreq >= 4900) "5ghz" else "2.4ghz"
        }
        return ""
    }

    private fun readSavedWifiSsids(): List<String> {
        val out = runSu("cmd wifi list-networks 2>/dev/null || true")
        val result = mutableListOf<String>()
        for (line in out.lines()) {
            val trimmed = line.trim()
            if (trimmed.isEmpty() || trimmed.startsWith("Network Id")) continue
            val parts = trimmed.split(Regex("\\s{2,}|\\t"))
            val ssid = parts.getOrNull(1)?.trim()?.removeSurrounding("\"")
            if (!ssid.isNullOrBlank()) result.add(ssid)
        }
        return result
    }

    /**
     * Disables 802.11 power-save on every discovered Wi-Fi & SoftAP interface (wlan0, ap0, swlan0,
     * softap0, vendor sap iface, etc.) to prevent 20-100ms beacon-sleep jitter spikes during calls.
     */
    private fun disableWifiPowerSave(forceLowLatency: Boolean = false) {
        if (!RootShell.hasRoot()) return
        val lowLatCmd = if (forceLowLatency) {
            "cmd wifi force-low-latency-mode enabled >/dev/null 2>&1 || true; " +
                "cmd wifi force-hi-perf-mode enabled >/dev/null 2>&1 || true; "
        } else {
            ""
        }
        val cmd = """
            settings put global wifi_sleep_policy 2 >/dev/null 2>&1 || true
            $lowLatCmd
            IFACES="wlan0 wlan1 ap0 ap1 swlan0 softap0"
            PROP_SAP=$(getprop ro.vendor.wifi.sap.interface 2>/dev/null)
            PROP_TETH=$(getprop wifi.tethering.interface 2>/dev/null)
            [ -n "${'$'}PROP_SAP" ] && IFACES="${'$'}IFACES ${'$'}PROP_SAP"
            [ -n "${'$'}PROP_TETH" ] && IFACES="${'$'}IFACES ${'$'}PROP_TETH"
            if command -v iw >/dev/null 2>&1; then
              IW_IFACES=$(iw dev 2>/dev/null | awk '/Interface /{print $2}')
              ALL_IFACES=$(printf '%s\n' ${'$'}IW_IFACES ${'$'}IFACES | tr ' ' '\n' | grep -v '^$' | sort -u)
              for IFACE in ${'$'}ALL_IFACES; do
                iw dev "${'$'}IFACE" set power_save off >/dev/null 2>&1 || true
              done
            elif command -v iwconfig >/dev/null 2>&1; then
              ALL_IFACES=$(printf '%s\n' ${'$'}IFACES | tr ' ' '\n' | grep -v '^$' | sort -u)
              for IFACE in ${'$'}ALL_IFACES; do
                iwconfig "${'$'}IFACE" power off >/dev/null 2>&1 || true
              done
            fi
        """.trimIndent()
        runSu(cmd)
    }

    private fun disableOsSoftApTimeout() {
        if (!RootShell.hasRoot()) return
        runSu(
            "settings put global soft_ap_timeout_enabled 0 2>/dev/null || true; " +
                "settings put secure soft_ap_timeout_enabled 0 2>/dev/null || true; " +
                "settings put system soft_ap_timeout_enabled 0 2>/dev/null || true; " +
                "settings put global wifi_ap_timeout_setting 0 2>/dev/null || true; " +
                "settings put secure wifi_ap_timeout_setting 0 2>/dev/null || true; " +
                "settings put global wifi_hotspot_auto_turn_off 0 2>/dev/null || true; " +
                "settings put secure wifi_hotspot_auto_turn_off 0 2>/dev/null || true; " +
                "settings put global softap_auto_shutdown 0 2>/dev/null || true; " +
                "settings put secure softap_auto_shutdown 0 2>/dev/null || true; " +
                "settings put global tether_auto_shutdown 0 2>/dev/null || true; " +
                "settings put global wifi_softap_timeout 0 2>/dev/null || true; " +
                "for f in /data/misc/apexdata/com.android.wifi/WifiConfigStoreSoftAp.xml /data/misc/wifi/WifiConfigStoreSoftAp.xml; do " +
                "  if [ -f \"\$f\" ]; then " +
                "    sed -i 's/name=\"AutoShutdownEnabled\" value=\"true\"/name=\"AutoShutdownEnabled\" value=\"false\"/g' \"\$f\" 2>/dev/null || true; " +
                "  fi; " +
                "done"
        )
        softApTimeoutDisabled = true
    }

    fun readCurrentWifiSsid(): String? {
        val fromApi = runCatching {
            @Suppress("DEPRECATION")
            val info = wifiManager?.connectionInfo
            info?.ssid?.trim()?.removeSurrounding("\"")?.takeIf {
                it.isNotBlank() && !it.equals("<unknown ssid>", ignoreCase = true) && it != "0x"
            }
        }.getOrNull()
        if (!fromApi.isNullOrBlank()) {
            cachedRootSsid = fromApi
            lastSsidNetworkEpoch = networkEpoch.get()
            return fromApi
        }

        val epoch = networkEpoch.get()
        val nowMs = System.currentTimeMillis()
        if (lastSsidNetworkEpoch == epoch && (cachedRootSsid != null || nowMs - lastRootSsidCheckMs < 15_000L)) {
            return cachedRootSsid
        }
        if (wifiManager?.isWifiEnabled != true) {
            cachedRootSsid = null
            lastSsidNetworkEpoch = epoch
            lastRootSsidCheckMs = nowMs
            return null
        }

        val fromRoot = runCatching {
            val out = runSu("cmd wifi status 2>/dev/null || dumpsys wifi 2>/dev/null | grep -m1 'SSID:'")
            val regex = Regex("""SSID:\s*"?([^",\n\r]+)"?""")
            regex.find(out)?.groupValues?.getOrNull(1)
                ?.trim()
                ?.removeSurrounding("\"")
                ?.takeIf { it.isNotBlank() && !it.equals("<unknown ssid>", ignoreCase = true) }
        }.getOrNull()
        cachedRootSsid = fromRoot
        lastSsidNetworkEpoch = epoch
        lastRootSsidCheckMs = nowMs
        return fromRoot
    }

    private fun readSystemHotspotCredentials(): Pair<String, String>? {
        if (!RootShell.hasRoot()) return null
        return runCatching {
            val xml = runSu(
                "cat /data/misc/apexdata/com.android.wifi/WifiConfigStoreSoftAp.xml 2>/dev/null || " +
                    "cat /data/misc/wifi/WifiConfigStoreSoftAp.xml 2>/dev/null || true"
            )
            if (xml.isNotBlank()) {
                val ssid = Regex("""<string\s+name="SSID">([^<]+)</string>""")
                    .find(xml)?.groupValues?.getOrNull(1)?.trim()
                val pass = Regex("""<string\s+name="(?:Passphrase|PreSharedKey)">([^<]*)</string>""")
                    .find(xml)?.groupValues?.getOrNull(1)?.trim().orEmpty()
                if (!ssid.isNullOrBlank()) {
                    return@runCatching decodeXmlEntities(ssid) to decodeXmlEntities(pass)
                }
            }
            val dump = runSu("dumpsys wifi 2>/dev/null | grep -A 12 -E 'mSoftApConfig|SoftApConfiguration' | head -n 20")
            if (dump.isNotBlank()) {
                val ssid = Regex("""(?:mSsid|SSID)\s*[=:]\s*"?([^",\n\r}]+)"?""")
                    .find(dump)?.groupValues?.getOrNull(1)?.trim()
                val pass = Regex("""(?:mPassphrase|Passphrase|mPreSharedKey)\s*[=:]\s*"?([^",\n\r}]+)"?""")
                    .find(dump)?.groupValues?.getOrNull(1)?.trim().orEmpty()
                if (!ssid.isNullOrBlank() && !ssid.equals("null", ignoreCase = true)) {
                    val cleanPass = if (pass.equals("null", ignoreCase = true)) "" else pass
                    return@runCatching ssid to cleanPass
                }
            }
            null
        }.getOrNull()
    }

    private fun decodeXmlEntities(raw: String): String {
        return raw
            .replace("&amp;", "&")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&quot;", "\"")
            .replace("&apos;", "'")
    }

    private fun ensureWifiEnabledViaRoot() {
        runSu("cmd wifi set-wifi-enabled enabled 2>/dev/null || svc wifi enable 2>/dev/null")
    }

    private fun forceConnectSavedOrOpenWifiViaRoot(ssid: String): Boolean {
        val safeSsid = shQuote(ssid)
        val listOut = runSu("cmd wifi list-networks 2>/dev/null")
        val netId = listOut.lines().firstNotNullOfOrNull { line ->
            val trimmed = line.trim()
            if (trimmed.isEmpty() || trimmed.startsWith("Network Id", ignoreCase = true)) return@firstNotNullOfOrNull null
            val parts = trimmed.split(Regex("\\s{2,}|\\t"))
            val idCol = parts.getOrNull(0)?.trim()?.takeIf { it.isNotEmpty() && it.all(Char::isDigit) }
            val ssidCol = parts.getOrNull(1)?.trim()?.removeSurrounding("\"")
            if (idCol != null && ssidCol != null && ssidCol.equals(ssid, ignoreCase = true)) idCol else null
        }

        if (netId != null) {
            val out = runSu(
                "wpa_cli -i wlan0 enable_network $netId 2>/dev/null && wpa_cli -i wlan0 select_network $netId 2>/dev/null"
            )
            if (out.contains("OK", ignoreCase = true)) {
                return true
            }
        }
        val res = runSu("cmd wifi connect-network $safeSsid open 2>/dev/null")
        return res.isNotBlank() && !res.contains("error", ignoreCase = true) && !res.contains("usage", ignoreCase = true)
    }

    private fun waitForHotspotUp(startOutput: String, timeoutMs: Long): Boolean {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (true) {
            if (verifyHotspotUp(startOutput)) return true
            if (System.currentTimeMillis() >= deadline) return false
            Thread.sleep(300L)
        }
    }

    private fun verifyHotspotUp(startOutput: String): Boolean {
        if (ActualChecklistHelper.isHotspotActive()) return true
        val status = runSu(
            "ip addr show 2>/dev/null | grep -E 'ap[0-9]|wlan1|swlan[0-9]|softap'; " +
                "dumpsys tethering 2>/dev/null | grep -m 3 -E 'Active|tethered|ap0|wlan1|swlan0' || true; " +
                "dumpsys wifi 2>/dev/null | grep -m 2 -E 'mSoftApState|curState=Started' || true"
        )
        return Regex("""\b(ap\d+|wlan1|swlan\d+|softap)\b""", RegexOption.IGNORE_CASE).containsMatchIn(status) ||
            status.contains("curState=Started", ignoreCase = true) ||
            status.contains("TETHERING_STATE_TETHERED", ignoreCase = true) ||
            startOutput.contains("started", ignoreCase = true) ||
            startOutput.contains("success", ignoreCase = true)
    }

    private fun rssiToBars(rssi: Int): Int = when {
        rssi >= -55 -> 4
        rssi >= -67 -> 3
        rssi >= -78 -> 2
        rssi >= -88 -> 1
        else -> 0
    }

    private fun shQuote(s: String): String = "'" + s.replace("'", "'\"'\"'") + "'"

    private fun updateStatus(note: String) {
        currentStatusNote = note
        onStatusChanged(note)
    }

    private fun runSu(command: String): String {
        if (!RootShell.hasRoot()) return ""
        return RootShell.exec(command, timeoutMs = 8_000L).output
    }

    companion object {
        private const val HOTSPOT_RETRY_COOLDOWN_MS = 2_000L
        private const val BAND_SWITCH_COOLDOWN_MS = 30_000L
    }
}
