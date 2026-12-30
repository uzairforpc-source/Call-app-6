package com.trrn.relay.gateway

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import androidx.core.app.NotificationCompat
import com.trrn.relay.R
import com.trrn.relay.protocol.CallState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Manages Gateway foreground notifications and the 2.2s incoming-call ACK safety fallback
 * that rings the Android phone locally if the Actor iPhone does not acknowledge in time.
 */
internal class GatewayNotificationHelper(
    private val context: Context,
    private val scope: CoroutineScope,
    private val onLog: (String) -> Unit
) {
    private var incomingAckJob: Job? = null
    @Volatile private var pendingIncomingAckId: String? = null
    @Volatile private var incomingAckReceived: Boolean = false
    @Volatile private var fallbackRingtone: Ringtone? = null

    fun createNotificationChannels() {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            context.getString(R.string.gateway_channel_name),
            NotificationManager.IMPORTANCE_LOW
        )
        nm.createNotificationChannel(channel)

        val fallbackChannel = NotificationChannel(
            FALLBACK_CHANNEL_ID,
            "Incoming Call Safety Fallback",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "Rings this phone normally if your Actor iPhone does not acknowledge an incoming call within 2 seconds."
        }
        nm.createNotificationChannel(fallbackChannel)
    }

    fun buildServiceNotification(text: String): Notification {
        return NotificationCompat.Builder(context, CHANNEL_ID)
            .setContentTitle("Simple Call — Actual Phone")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_phone_call)
            .setOngoing(true)
            .build()
    }

    fun startIncomingAckWatchdog(requestId: String, number: String) {
        cancelIncomingAckAndFallbackRing()
        pendingIncomingAckId = requestId
        incomingAckReceived = false
        incomingAckJob = scope.launch {
            delay(2200L)
            if (!incomingAckReceived &&
                TelecomStateRegistry.callState.value == CallState.RINGING &&
                (requestId.isEmpty() || TelecomStateRegistry.activeRequestId.value == requestId)
            ) {
                onLog("No response from Actor phone within 2s — ringing normally on this phone.")
                triggerLocalFallbackRing(number)
            }
        }
    }

    fun handleIncomingAck(requestId: String?) {
        val matches = pendingIncomingAckId.isNullOrEmpty() ||
            requestId.isNullOrEmpty() ||
            requestId == pendingIncomingAckId
        if (matches) {
            incomingAckReceived = true
            cancelIncomingAckAndFallbackRing()
            onLog("Actor phone acknowledged incoming call.")
        }
    }

    fun triggerLocalFallbackRing(number: String) {
        runCatching {
            val nm = context.getSystemService(NotificationManager::class.java)
            val display = number.ifBlank { "Incoming Call" }
            val openIntent = Intent(context, NormalCallActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            }
            val pi = PendingIntent.getActivity(
                context,
                0,
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val notif = NotificationCompat.Builder(context, FALLBACK_CHANNEL_ID)
                .setContentTitle("Incoming Call (Actor Unreachable)")
                .setContentText(display)
                .setSmallIcon(android.R.drawable.sym_call_incoming)
                .setPriority(NotificationCompat.PRIORITY_MAX)
                .setCategory(NotificationCompat.CATEGORY_CALL)
                .setContentIntent(pi)
                .setAutoCancel(true)
                .build()
            nm?.notify(FALLBACK_NOTIFICATION_ID, notif)
        }
        runCatching {
            val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
            val ringtone = RingtoneManager.getRingtone(context, uri)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                ringtone?.isLooping = true
            }
            fallbackRingtone = ringtone
            ringtone?.play()
        }
    }

    fun cancelIncomingAckAndFallbackRing() {
        incomingAckJob?.cancel()
        incomingAckJob = null
        pendingIncomingAckId = null
        runCatching { fallbackRingtone?.stop() }
        fallbackRingtone = null
        runCatching {
            context.getSystemService(NotificationManager::class.java)?.cancel(FALLBACK_NOTIFICATION_ID)
        }
    }

    companion object {
        const val CHANNEL_ID = "trrn_gateway_channel"
        const val FALLBACK_CHANNEL_ID = "trrn_fallback_calls"
        const val NOTIFICATION_ID = 47800
        const val FALLBACK_NOTIFICATION_ID = 47801
    }
}
