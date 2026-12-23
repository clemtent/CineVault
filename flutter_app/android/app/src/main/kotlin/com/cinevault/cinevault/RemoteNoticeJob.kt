package com.cinevault.cinevault

import android.Manifest
import android.app.Notification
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
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.net.URI
import javax.net.ssl.HttpsURLConnection

class RemoteNoticeJob : JobService() {
    private class Run(val params: JobParameters) {
        @Volatile var stopped = false
        @Volatile var connection: HttpsURLConnection? = null
    }

    private var active: Run? = null

    override fun onStartJob(params: JobParameters): Boolean {
        val run = Run(params)
        active = run
        Thread({
            try { check(run) } catch (_: Exception) {
                // Keep the previous cursor and let Android's next periodic run retry.
            } finally {
                run.connection?.disconnect()
                mainExecutorCompat {
                    if (active === run && !run.stopped) {
                        active = null
                        jobFinished(run.params, false)
                    }
                }
            }
        }, "cv-notification-check").start()
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        active?.let { run ->
            run.stopped = true
            run.connection?.disconnect()
        }
        active = null
        return true
    }

    private fun mainExecutorCompat(callback: () -> Unit) {
        android.os.Handler(mainLooper).post(callback)
    }

    private fun check(run: Run) {
        val session = synchronized(lock) { readSession(this) } ?: return
        if (!canNotify(this)) {
            synchronized(lock) { if (readSession(this) == session) clear(this) }
            return
        }
        val base = httpsBase(session.origin) ?: return
        val url = URI("$base/api/notifications/mobile?after=${session.cursor}").toURL()
        val connection = url.openConnection() as HttpsURLConnection
        run.connection = connection
        if (run.stopped) return
        connection.instanceFollowRedirects = false
        connection.connectTimeout = 8000
        connection.readTimeout = 8000
        connection.setRequestProperty("X-Auth-Token", session.token)
        connection.setRequestProperty("Accept", "application/json")
        val status = connection.responseCode
        if (run.stopped) return
        if (status == 401) {
            synchronized(lock) { if (readSession(this) == session) clear(this) }
            return
        }
        if (status != 200) return
        val payload = connection.inputStream.bufferedReader().use { reader ->
            val buffer = CharArray(4096)
            var size = 0
            while (size < buffer.size) {
                val read = reader.read(buffer, size, buffer.size - size)
                if (read < 0) break
                size += read
            }
            if (size == buffer.size) return
            JSONObject(String(buffer, 0, size))
        }
        val cursor = payload.optLong("cursor", -1)
        val count = payload.optInt("count", 0)
        if (cursor < 0 || cursor < session.cursor) return
        synchronized(lock) {
            if (run.stopped || readSession(this) != session) return
            if (!canNotify(this)) {
                clear(this)
                return
            }
            if (session.cursor >= 0 && count > 0) displayNotice(count)
            prefs(this).edit().putLong(KEY_CURSOR, cursor).apply()
        }
    }

    private fun displayNotice(count: Int) {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        val launch = Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val openApp = PendingIntent.getActivity(this, NOTICE_ID, launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(NotificationChannel(CHANNEL, "Calendrier et demandes", NotificationManager.IMPORTANCE_DEFAULT))
            Notification.Builder(this, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val body = if (count == 1) "Une nouveauté dans ton calendrier ou tes demandes."
            else "$count nouveautés dans ton calendrier ou tes demandes."
        manager.notify(NOTICE_ID, builder.setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("CinéVault").setContentText(body).setContentIntent(openApp)
            .setVisibility(Notification.VISIBILITY_PRIVATE).setAutoCancel(true).build())
    }

    companion object {
        private const val JOB_ID = 26409
        private const val NOTICE_ID = 26410
        private const val CHANNEL = "cv_calendar_updates"
        private const val KEY_CURSOR = "cursor"
        private val lock = Any()

        private data class Session(val origin: String, val token: String, val cursor: Long)

        private fun prefs(context: Context) = context.getSharedPreferences("cv_remote_notices", Context.MODE_PRIVATE)

        private fun readSession(context: Context): Session? {
            val preferences = prefs(context)
            val origin = preferences.getString("origin", null) ?: return null
            val token = preferences.getString("token", null) ?: return null
            return Session(origin, token, preferences.getLong(KEY_CURSOR, -1))
        }

        private fun httpsBase(value: String): String? = try {
            val parsed = URI(value.trimEnd('/'))
            if (parsed.scheme == "https" && !parsed.host.isNullOrEmpty() && parsed.userInfo == null &&
                parsed.rawQuery == null && parsed.rawFragment == null) parsed.toString() else null
        } catch (_: Exception) { null }

        private fun canNotify(context: Context): Boolean {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return false
            if (!manager.areNotificationsEnabled()) return false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return false
            return Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                manager.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE
        }

        private fun clear(context: Context) {
            context.getSystemService(JobScheduler::class.java)?.cancel(JOB_ID)
            context.getSystemService(NotificationManager::class.java)?.cancel(NOTICE_ID)
            prefs(context).edit().clear().apply()
        }

        private fun configure(context: Context, endpoint: String?, token: String?): String = synchronized(lock) {
            if (endpoint == null || token.isNullOrEmpty()) {
                clear(context)
                return@synchronized "disabled"
            }
            val base = httpsBase(endpoint)
            if (base == null || !canNotify(context)) {
                clear(context)
                return@synchronized if (base == null) "https_required" else "permission_required"
            }
            val scheduler = context.getSystemService(JobScheduler::class.java) ?: return@synchronized "unavailable"
            val session = readSession(context)
            if (session?.token != token || session.origin != base) {
                clear(context)
                prefs(context).edit().putString("origin", base).putString("token", token).apply()
            }
            if (scheduler.getPendingJob(JOB_ID) != null) return@synchronized "scheduled"
            val job = JobInfo.Builder(JOB_ID, ComponentName(context, RemoteNoticeJob::class.java))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setPeriodic(15 * 60 * 1000L)
                .setPersisted(true)
                .build()
            if (scheduler.schedule(job) == JobScheduler.RESULT_SUCCESS) "scheduled" else {
                clear(context)
                "unavailable"
            }
        }

        fun register(context: Context, messenger: BinaryMessenger) {
            val app = context.applicationContext
            MethodChannel(messenger, "cinevault/remote-notices").setMethodCallHandler { call, result ->
                when (call.method) {
                    "configure" -> result.success(try {
                        configure(app, call.argument<String>("endpoint"), call.argument<String>("token"))
                    } catch (_: Exception) { "unavailable" })
                    else -> result.notImplemented()
                }
            }
        }
    }
}
