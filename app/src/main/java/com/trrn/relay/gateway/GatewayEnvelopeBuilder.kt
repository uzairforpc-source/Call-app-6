package com.trrn.relay.gateway

import android.os.Build
import com.trrn.relay.protocol.SignalingEnvelope

/**
 * Pure stateless builders for Gateway signaling status/state envelopes
 * and Hotspot network interface classification.
 */
internal object GatewayEnvelopeBuilder {

    fun buildHostStatusEnvelope(
        state: GatewayDashboardState,
        appVersionName: String,
        appVersionCode: Long,
        knownAddresses: List<String>
    ): SignalingEnvelope {
        return SignalingEnvelope(
            type = "HOST_STATUS",
            deviceId = state.deviceId,
            deviceName = Build.MODEL ?: "Actual Phone",
            appVersionName = appVersionName,
            appVersionCode = appVersionCode,
            simReady = state.simReady,
            simCarrier = state.simCarrier,
            simSlots = state.simSlots,
            activeSimSlot = state.activeSimSlot,
            rootGranted = state.rootGranted,
            captureAudioOutput = state.captureAudioOutput,
            modifyAudioRouting = state.modifyAudioRouting,
            audioHalStatus = state.audioHalStatus,
            audioDiagnostic = state.audioDiagnostic,
            localIp = state.localIp,
            knownAddresses = knownAddresses,
            connectedTerminals = state.connectedTerminals,
            state = state.callState.name,
            activeNumber = state.activeNumber,
            voiceBoostPercent = state.voiceBoostPercent
        )
    }

    fun buildDeviceStateEnvelope(
        deviceId: String,
        snap: DeviceControlSnapshot,
        requestId: String?,
        success: Boolean,
        hotspotSsid: String,
        hotspotPassword: String,
        hotspotBand: String?,
        wifiSsid: String?,
        internetSource: String?
    ): SignalingEnvelope {
        return SignalingEnvelope(
            type = "DEVICE_STATE",
            deviceId = deviceId,
            requestId = requestId,
            success = success,
            message = snap.message,
            mobileDataEnabled = snap.mobileDataEnabled,
            dataSimSlot = snap.dataSimSlot,
            hotspotEnabled = snap.hotspotEnabled,
            hotspotSsid = hotspotSsid,
            hotspotPassword = hotspotPassword,
            hotspotBand = hotspotBand,
            wifiEnabled = snap.wifiEnabled,
            wifiSsid = wifiSsid,
            internetSource = internetSource,
            bluetoothEnabled = snap.bluetoothEnabled,
            airplaneModeEnabled = snap.airplaneModeEnabled,
            flashlightEnabled = snap.flashlightEnabled,
            ringerMode = snap.ringerMode,
            batteryPercent = snap.batteryPercent,
            batteryCharging = snap.batteryCharging,
            screenOn = snap.screenOn,
            ringVolume = snap.ringVolume,
            ringMaxVolume = snap.ringMaxVolume,
            mediaVolume = snap.mediaVolume,
            mediaMaxVolume = snap.mediaMaxVolume,
            alarmVolume = snap.alarmVolume,
            alarmMaxVolume = snap.alarmMaxVolume,
            callVolume = snap.callVolume,
            callMaxVolume = snap.callMaxVolume,
            timestamp = System.currentTimeMillis()
        )
    }

    fun isCellularInterface(rawName: String?): Boolean {
        val name = rawName?.lowercase().orEmpty()
        return name.startsWith("rmnet") ||
            name.startsWith("ccmni") ||
            name.startsWith("pdp") ||
            name.startsWith("v4-rmnet") ||
            name.startsWith("seth_w") ||
            name.startsWith("clat") ||
            name.startsWith("dummy")
    }

    fun interfacePriority(rawName: String?, ip: String): Int {
        val name = rawName?.lowercase().orEmpty()
        return when {
            name.startsWith("ap") || name.startsWith("swlan") || name.startsWith("softap") -> 0
            name.startsWith("wlan") && name != "wlan0" -> 1
            ip.startsWith("192.168.43.") ||
                ip.startsWith("192.168.49.") ||
                ip.startsWith("192.168.137.") ||
                ip.startsWith("192.168.225.") -> 2
            name.startsWith("rndis") || name.startsWith("tether") -> 3
            else -> 4
        }
    }
}
