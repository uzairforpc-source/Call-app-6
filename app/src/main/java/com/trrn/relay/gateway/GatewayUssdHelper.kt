package com.trrn.relay.gateway

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import com.trrn.relay.protocol.EmergencyGuard
import com.trrn.relay.protocol.SignalingEnvelope
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Coordinates single-shot and interactive USSD sessions, timeouts, and cancellation tracking
 * on behalf of [GatewayForegroundService].
 */
internal class GatewayUssdHelper(
    private val context: Context,
    private val scope: CoroutineScope,
    private val onStateChanged: (simSlot: Int?, activeCode: String?, activeMessage: String?) -> Unit,
    private val onBroadcast: (SignalingEnvelope) -> Unit,
    private val onLog: (String) -> Unit
) {
    private var ussdTimeoutJob: Job? = null
    @Volatile var activeRequestId: String? = null
        private set
    private val cancelledRequestIds = ConcurrentHashMap.newKeySet<String>()

    fun recordCancelled(id: String) {
        if (cancelledRequestIds.size > 128) {
            cancelledRequestIds.clear()
        }
        cancelledRequestIds.add(id)
    }

    fun isCancelled(id: String): Boolean = cancelledRequestIds.contains(id)

    fun cancelTimeout() {
        ussdTimeoutJob?.cancel()
        ussdTimeoutJob = null
    }

    fun clearActive(clearState: Boolean = true) {
        cancelTimeout()
        activeRequestId = null
        if (clearState) {
            onStateChanged(null, null, null)
        }
    }

    fun dismissActive(logMessage: String = "USSD closed on Actual phone.") {
        val reqId = activeRequestId
        if (!reqId.isNullOrBlank()) {
            recordCancelled(reqId)
        }
        clearActive(clearState = true)
        InteractiveUssdBridge.cancelSession()
        onLog(logMessage)
    }

    fun cancelFromRemote(cancelId: String?) {
        if (!cancelId.isNullOrBlank()) {
            recordCancelled(cancelId)
        }
        if (cancelId.isNullOrBlank() || cancelId == activeRequestId) {
            clearActive(clearState = true)
            InteractiveUssdBridge.cancelSession()
        }
        onLog("USSD session cancelled from Actor phone.")
    }

    fun onInteractiveEvent(evt: InteractiveUssdEvent) {
        if (cancelledRequestIds.contains(evt.requestId)) {
            InteractiveUssdBridge.cancelSession()
            return
        }
        if (evt.state == "menu") {
            resetTimeout(evt.requestId, evt.code, evt.simSlot, 60_000L)
            onStateChanged(null, evt.code, evt.message)
        } else {
            cancelTimeout()
            if (activeRequestId == evt.requestId) {
                activeRequestId = null
            }
            onStateChanged(null, null, null)
        }
        onLog("USSD ${evt.code} [${evt.state}]")
        onBroadcast(
            SignalingEnvelope(
                type = "USSD_STATE",
                state = evt.state,
                ussdCode = evt.code,
                simSlot = evt.simSlot,
                requestId = evt.requestId,
                message = evt.message,
                canReply = evt.canReply,
                canCancel = evt.canCancel
            )
        )
    }

    fun resetTimeout(reqId: String, code: String, simSlot: Int, timeoutMs: Long = 60_000L) {
        ussdTimeoutJob?.cancel()
        ussdTimeoutJob = scope.launch {
            delay(timeoutMs)
            if (activeRequestId == reqId && !cancelledRequestIds.contains(reqId)) {
                activeRequestId = null
                InteractiveUssdBridge.cancelSession()
                onStateChanged(null, null, null)
                onLog("USSD $code timed out after ${timeoutMs / 1000}s.")
                onBroadcast(
                    SignalingEnvelope(
                        type = "USSD_STATE",
                        state = "error",
                        ussdCode = code,
                        simSlot = simSlot,
                        requestId = reqId,
                        message = "No response from carrier after ${timeoutMs / 1000} seconds.",
                        canReply = false,
                        canCancel = false
                    )
                )
            }
        }
    }

    @SuppressLint("MissingPermission")
    fun executeRequest(rawCode: String, requestedSlot: Int, requestId: String?) {
        val code = EmergencyGuard.sanitize(rawCode)
        val simSlot = requestedSlot.coerceIn(0, 1)
        val reqId = requestId?.takeIf { it.isNotBlank() } ?: UUID.randomUUID().toString()
        InteractiveUssdBridge.cancelSession()
        activeRequestId = reqId
        val runningMsg = "Running $code on SIM ${simSlot + 1}..."
        onStateChanged(simSlot, code, runningMsg)
        onLog("Running USSD $code on SIM ${simSlot + 1}...")
        onBroadcast(
            SignalingEnvelope(
                type = "USSD_STATE",
                state = "running",
                ussdCode = code,
                simSlot = simSlot,
                requestId = reqId,
                message = runningMsg,
                canReply = false,
                canCancel = true
            )
        )

        resetTimeout(reqId, code, simSlot, 35_000L)

        val baseTm = context.getSystemService(TelephonyManager::class.java)
        val sm = context.getSystemService(SubscriptionManager::class.java)
        val sub = sm?.activeSubscriptionInfoList.orEmpty().firstOrNull { it.simSlotIndex == simSlot }
        val tm = if (sub != null) baseTm?.createForSubscriptionId(sub.subscriptionId) else baseTm

        if (tm == null) {
            clearActive(clearState = true)
            onBroadcast(
                SignalingEnvelope(
                    type = "USSD_STATE",
                    state = "error",
                    ussdCode = code,
                    simSlot = simSlot,
                    requestId = reqId,
                    message = "Mobile network unavailable for USSD.",
                    canReply = false,
                    canCancel = false
                )
            )
            return
        }

        val callback = object : TelephonyManager.UssdResponseCallback() {
            override fun onReceiveUssdResponse(
                telephonyManager: TelephonyManager,
                request: String,
                response: CharSequence
            ) {
                cancelTimeout()
                if (activeRequestId == reqId) {
                    activeRequestId = null
                    onStateChanged(null, null, null)
                }
                if (cancelledRequestIds.contains(reqId)) {
                    onLog("Ignored late USSD $code response (already closed).")
                    return
                }
                val text = response.toString()
                onLog("USSD $code response received.")
                onBroadcast(
                    SignalingEnvelope(
                        type = "USSD_STATE",
                        state = "response",
                        ussdCode = code,
                        simSlot = simSlot,
                        requestId = reqId,
                        message = text,
                        canReply = false,
                        canCancel = false
                    )
                )
            }

            override fun onReceiveUssdResponseFailed(
                telephonyManager: TelephonyManager,
                request: String,
                failureCode: Int
            ) {
                if (cancelledRequestIds.contains(reqId)) {
                    cancelTimeout()
                    if (activeRequestId == reqId) {
                        activeRequestId = null
                        onStateChanged(null, null, null)
                    }
                    onLog("Ignored late USSD $code error (already closed).")
                    return
                }
                if (failureCode != TelephonyManager.USSD_ERROR_SERVICE_UNAVAIL) {
                    onLog("USSD $code requires interactive session (code $failureCode) — launching menu bridge...")
                    onBroadcast(
                        SignalingEnvelope(
                            type = "USSD_STATE",
                            state = "running",
                            ussdCode = code,
                            simSlot = simSlot,
                            requestId = reqId,
                            message = "Opening interactive carrier menu for $code...",
                            canReply = false,
                            canCancel = true
                        )
                    )
                    resetTimeout(reqId, code, simSlot, 60_000L)
                    InteractiveUssdBridge.startSession(
                        context = context,
                        scope = scope,
                        code = code,
                        simSlot = simSlot,
                        requestId = reqId
                    )
                    return
                }

                cancelTimeout()
                if (activeRequestId == reqId) {
                    activeRequestId = null
                    onStateChanged(null, null, null)
                }
                val errText = "Carrier USSD service unavailable."
                onLog("USSD $code failed: $errText")
                onBroadcast(
                    SignalingEnvelope(
                        type = "USSD_STATE",
                        state = "error",
                        ussdCode = code,
                        simSlot = simSlot,
                        requestId = reqId,
                        message = errText,
                        canReply = false,
                        canCancel = false
                    )
                )
            }
        }

        runCatching {
            tm.sendUssdRequest(code, callback, Handler(Looper.getMainLooper()))
        }.onFailure { err ->
            onLog("sendUssdRequest threw (${err.message}) — trying interactive menu bridge for $code...")
            resetTimeout(reqId, code, simSlot, 60_000L)
            InteractiveUssdBridge.startSession(
                context = context,
                scope = scope,
                code = code,
                simSlot = simSlot,
                requestId = reqId
            )
        }
    }

    fun shutdown() {
        cancelTimeout()
        InteractiveUssdBridge.cancelSession()
    }
}
