package com.example.signage_recce.tracking

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.example.signage_recce.MainActivity
import com.example.signage_recce.R

/**
 * Watchdog for the ONE tracking service, run by the system JobScheduler about every 15 minutes while project sessions are active.
 * Android (low memory) or a phone maker's battery manager may end the app process; START_STICKY alone does not always bring the
 * service back. When the saved configuration says tracking is active but the service is not running:
 *
 *  - Android 10 and lower: the service is started again (allowed from the background there; while-in-use location still applies to
 *    a foreground service started this way on these versions). The service reports the silent period as SERVICE_INTERRUPTED.
 *  - Android 11+: a foreground service started from the background does not get "while in use" location, and Android 12+ refuses
 *    the start itself, so nothing is started; the person gets ONE notification to open the app (which starts tracking normally).
 *
 * It never starts tracking that was not started by the person (only the saved "active" configuration), never creates a session and
 * does not run after the last session ended (cancelled with the service). Force Stop cancels jobs too: nothing can run until the app
 * is opened again.
 */
class TrackingWatchdogJob : JobService() {
    override fun onStartJob(params: JobParameters?): Boolean {
        check(applicationContext)
        return false
    }

    override fun onStopJob(params: JobParameters?): Boolean = true

    companion object {
        private const val JOB_ID = 7110
        private const val NOTICE_ID = 7104
        private const val PERIOD_MS = 15 * 60_000L

        fun schedule(ctx: Context) {
            try {
                val js = ctx.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler
                if (js.getPendingJob(JOB_ID) != null) return
                js.schedule(JobInfo.Builder(JOB_ID, ComponentName(ctx, TrackingWatchdogJob::class.java)).setPeriodic(PERIOD_MS).build())
            } catch (_: Exception) {}
        }

        fun cancel(ctx: Context) {
            try { (ctx.getSystemService(Context.JOB_SCHEDULER_SERVICE) as JobScheduler).cancel(JOB_ID) } catch (_: Exception) {}
            try { (ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(NOTICE_ID) } catch (_: Exception) {}
        }

        /** What the watchdog decides; split out so the rule is readable: restart only up to Android 10, else ask the person. */
        fun action(sdk: Int, active: Boolean, running: Boolean): String = when {
            !active -> "CANCEL"
            running -> "NONE"
            sdk <= 29 -> "RESTART"
            else -> "NOTIFY"
        }

        fun check(ctx: Context) {
            val prefs = ctx.getSharedPreferences(TrackingService.PREFS, Context.MODE_PRIVATE)
            when (action(Build.VERSION.SDK_INT, prefs.getBoolean("active", false), TrackingService.running)) {
                "CANCEL" -> cancel(ctx)
                "RESTART" -> try {
                    // No action: the service reads the saved configuration (same path as a system sticky restart).
                    ContextCompat.startForegroundService(ctx, Intent(ctx, TrackingService::class.java))
                } catch (e: Exception) {
                    prefs.edit().putString("fgError", e.javaClass.simpleName).apply()
                    notify(ctx)
                }
                "NOTIFY" -> notify(ctx)
            }
        }

        private fun notify(ctx: Context) {
            try {
                val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                if (Build.VERSION.SDK_INT >= 26) nm.createNotificationChannel(NotificationChannel(TrackingService.CH_ALERT, "Tracking alerts", NotificationManager.IMPORTANCE_HIGH))
                val open = PendingIntent.getActivity(ctx, 4, Intent(ctx, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                    putExtra(TrackingService.EXTRA_ROUTE, TrackingService.ROUTE_STATUS)
                }, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                val text = "The phone stopped live tracking of your started project. Open the app to continue tracking."
                nm.notify(NOTICE_ID, NotificationCompat.Builder(ctx, TrackingService.CH_ALERT)
                    .setSmallIcon(R.mipmap.ic_launcher)
                    .setContentTitle("Live Tracking Stopped")
                    .setContentText(text)
                    .setStyle(NotificationCompat.BigTextStyle().bigText(text))
                    .setPriority(NotificationCompat.PRIORITY_HIGH)
                    .setOnlyAlertOnce(true)
                    .setAutoCancel(true)
                    .setContentIntent(open)
                    .addAction(0, "Open App", open)
                    .build())
            } catch (_: Exception) {}
        }
    }
}
