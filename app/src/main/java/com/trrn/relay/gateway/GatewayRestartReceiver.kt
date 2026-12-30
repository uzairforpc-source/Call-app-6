package com.trrn.relay.gateway

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.content.ContextCompat
import com.trrn.relay.data.AppPreferences
import com.trrn.relay.protocol.AppRole

/**
 * Restarts [GatewayForegroundService] after task removal, OS memory kills, or watchdog alarms
 * when the device is configured in [AppRole.GATEWAY] mode.
 */
class GatewayRestartReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val appCtx = context.applicationContext
        if (AppPreferences(appCtx).getSelectedRole() != AppRole.GATEWAY) return

        val serviceIntent = Intent(appCtx, GatewayForegroundService::class.java).apply {
            action = ACTION_RESTART_GATEWAY
        }
        val started = runCatching {
            ContextCompat.startForegroundService(appCtx, serviceIntent)
            true
        }.getOrDefault(false)

        if (!started) {
            val pendingResult = goAsync()
            Thread {
                try {
                    if (RootShell.hasRoot()) {
                        val pkg = appCtx.packageName
                        RootShell.exec(
                            "dumpsys deviceidle whitelist +$pkg >/dev/null 2>&1 || true; " +
                                "am start-foreground-service -n $pkg/.gateway.GatewayForegroundService >/dev/null 2>&1 || " +
                                "am startservice -n $pkg/.gateway.GatewayForegroundService >/dev/null 2>&1 || true",
                            timeoutMs = 8_000L
                        )
                    }
                } finally {
                    runCatching { pendingResult.finish() }
                }
            }.start()
        }
    }

    companion object {
        const val ACTION_RESTART_GATEWAY = "com.trrn.relay.ACTION_RESTART_GATEWAY"
    }
}
