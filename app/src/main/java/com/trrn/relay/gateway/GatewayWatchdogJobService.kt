package com.trrn.relay.gateway

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import androidx.core.content.ContextCompat
import com.trrn.relay.data.AppPreferences
import com.trrn.relay.protocol.AppRole

/**
 * Persisted periodic JobScheduler watchdog (15-minute minimum OS interval) ensuring
 * [GatewayForegroundService] returns even on aggressive OEM battery killers.
 */
class GatewayWatchdogJobService : JobService() {
    override fun onStartJob(params: JobParameters?): Boolean {
        val appCtx = applicationContext
        if (AppPreferences(appCtx).getSelectedRole() == AppRole.GATEWAY) {
            val intent = Intent(appCtx, GatewayForegroundService::class.java)
            runCatching {
                ContextCompat.startForegroundService(appCtx, intent)
            }
            schedule(appCtx)
        }
        return false
    }

    override fun onStopJob(params: JobParameters?): Boolean = true

    companion object {
        private const val JOB_ID = 47811
        private const val INTERVAL_MS = 15L * 60L * 1000L

        fun schedule(context: Context) {
            runCatching {
                val scheduler = context.getSystemService(JobScheduler::class.java) ?: return
                val component = ComponentName(context, GatewayWatchdogJobService::class.java)
                val existing = scheduler.getPendingJob(JOB_ID)
                if (existing != null) return
                val info = JobInfo.Builder(JOB_ID, component)
                    .setPeriodic(INTERVAL_MS)
                    .setPersisted(true)
                    .setRequiredNetworkType(JobInfo.NETWORK_TYPE_NONE)
                    .build()
                scheduler.schedule(info)
            }
        }

        fun cancel(context: Context) {
            runCatching {
                context.getSystemService(JobScheduler::class.java)?.cancel(JOB_ID)
            }
        }
    }
}
