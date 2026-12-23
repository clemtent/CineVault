package com.cinevault.cinevault

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.app.UiModeManager
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.media.tv.TvContract.WatchNextPrograms
import android.net.Uri
import android.os.Build
import android.util.Log

internal object TvWatchNext {
    private const val KEY_PREFIX = "cinevault.resume:"
    private const val GOOGLE_TV_EXPERIENCE = "com.google.android.feature.AMATI_EXPERIENCE"
    private const val TAG = "CineVaultWatchNext"
    const val ACTION_RESUME = "com.cinevault.WATCH_NEXT"

    fun capability(context: Context): String {
        val manager = context.getSystemService(UiModeManager::class.java)
        val features = context.packageManager
        val television = manager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
            features.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        if (!television || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return "unsupported"
        if (features.hasSystemFeature(GOOGLE_TV_EXPERIENCE)) return "google_tv"
        return "ready"
    }

    fun sync(context: Context, programs: List<Map<String, Any?>>): Map<String, Any> {
        val capability = capability(context)
        if (capability == "unsupported") return mapOf("status" to capability, "count" to 0)
        return try {
            // Google TV's system row requires partner approval. Remove stale local rows from
            // older versions, while preserving the user's opt-in for compatible launchers.
            val count = writePrograms(context, if (capability == "google_tv") emptyList() else programs)
            mapOf("status" to if (capability == "google_tv") capability else if (count == 0) "empty" else "published",
                "count" to count)
        } catch (error: Exception) {
            Log.w(TAG, "Could not synchronize the Android TV provider (${error.javaClass.simpleName})")
            mapOf("status" to if (capability == "google_tv") capability else "provider_error", "count" to 0)
        }
    }

    private fun writePrograms(context: Context, programs: List<Map<String, Any?>>): Int {
        val resolver = context.contentResolver
        val table = WatchNextPrograms.CONTENT_URI
        val current = mutableMapOf<String, Long>()
        val projection = arrayOf("_id", WatchNextPrograms.COLUMN_INTERNAL_PROVIDER_ID)
        resolver.query(table, projection, null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                val key = cursor.getString(1) ?: continue
                if (key.startsWith(KEY_PREFIX)) current[key] = cursor.getLong(0)
            }
        } ?: error("Watch Next provider unavailable")

        var written = 0
        for (program in programs) {
            val id = (program["id"] as? String)?.takeIf(String::isNotBlank) ?: continue
            val title = (program["title"] as? String)?.takeIf(String::isNotBlank) ?: continue
            val account = program["account"] as? Number ?: continue
            val key = KEY_PREFIX + id
            val episode = program["episode"] == true
            val next = program["next"] == true
            val destination = Uri.Builder().scheme("cinevault").authority("tv-resume")
                .appendQueryParameter("id", id).appendQueryParameter("account", account.toString()).build()
            val launch = Intent(Intent.ACTION_VIEW, destination, context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            val values = ContentValues().apply {
                put(WatchNextPrograms.COLUMN_INTERNAL_PROVIDER_ID, key)
                put(WatchNextPrograms.COLUMN_CONTENT_ID, id)
                put(WatchNextPrograms.COLUMN_TITLE, title)
                put(WatchNextPrograms.COLUMN_TYPE, if (episode) WatchNextPrograms.TYPE_TV_EPISODE else WatchNextPrograms.TYPE_MOVIE)
                put(WatchNextPrograms.COLUMN_WATCH_NEXT_TYPE,
                    if (next) WatchNextPrograms.WATCH_NEXT_TYPE_NEXT else WatchNextPrograms.WATCH_NEXT_TYPE_CONTINUE)
                put(WatchNextPrograms.COLUMN_LAST_ENGAGEMENT_TIME_UTC_MILLIS,
                    (program["engaged"] as? Number)?.toLong() ?: System.currentTimeMillis())
                val duration = (program["duration"] as? Number)?.toLong()?.coerceAtLeast(0) ?: 0
                val position = (program["position"] as? Number)?.toLong()?.coerceIn(0, duration) ?: 0
                if (duration > 0) {
                    put(WatchNextPrograms.COLUMN_LAST_PLAYBACK_POSITION_MILLIS, position * 1000L)
                    put(WatchNextPrograms.COLUMN_DURATION_MILLIS, duration * 1000L)
                }
                put(WatchNextPrograms.COLUMN_INTENT_URI, launch.toUri(Intent.URI_INTENT_SCHEME))
                val art = (program["art"] as? String)?.takeIf(String::isNotBlank)
                put(WatchNextPrograms.COLUMN_POSTER_ART_URI,
                    art ?: "android.resource://${context.packageName}/${R.drawable.tv_banner}")
                put(WatchNextPrograms.COLUMN_POSTER_ART_ASPECT_RATIO,
                    if (art == null || program["wide"] == true) WatchNextPrograms.ASPECT_RATIO_16_9 else WatchNextPrograms.ASPECT_RATIO_2_3)
                if (episode) {
                    val episodeTitle = program["episodeTitle"] as? String
                    put(WatchNextPrograms.COLUMN_EPISODE_TITLE, episodeTitle)
                    put(WatchNextPrograms.COLUMN_SHORT_DESCRIPTION, episodeTitle)
                    put(WatchNextPrograms.COLUMN_SEASON_DISPLAY_NUMBER, (program["season"] as? Int)?.toString())
                    put(WatchNextPrograms.COLUMN_EPISODE_DISPLAY_NUMBER, (program["episodeNumber"] as? Int)?.toString())
                }
            }
            val rowId = current.remove(key)
            val updated = rowId != null &&
                resolver.update(ContentUris.withAppendedId(table, rowId), values, null, null) > 0
            if (!updated && resolver.insert(table, values) == null) {
                error("Watch Next provider refused a program")
            }
            written++
        }
        for (id in current.values) {
            resolver.delete(ContentUris.withAppendedId(table, id), null, null)
        }
        return written
    }
}
