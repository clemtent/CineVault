package com.cinevault.cinevault

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.RectF

/** Helpers partagés par les widgets CinéVault. */
object WidgetUtils {
    /** PendingIntent qui ouvre l'app (avec éventuellement le fichier à reprendre). */
    fun openApp(context: Context, reqId: Int, extraFile: String?): PendingIntent {
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: Intent()
        if (!extraFile.isNullOrEmpty()) launch.putExtra("cw_file", extraFile)
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        return PendingIntent.getActivity(context, reqId, launch, flags)
    }

    /** Décode une affiche et arrondit ses coins (pour un rendu premium). */
    fun rounded(path: String?, radiusDp: Float, context: Context): Bitmap? {
        if (path.isNullOrEmpty()) return null
        val src = try { BitmapFactory.decodeFile(path) } catch (_: Exception) { null } ?: return null
        val r = radiusDp * context.resources.displayMetrics.density
        val out = Bitmap.createBitmap(src.width, src.height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        val rect = RectF(0f, 0f, src.width.toFloat(), src.height.toFloat())
        canvas.drawRoundRect(rect, r, r, paint)
        paint.xfermode = PorterDuffXfermode(PorterDuff.Mode.SRC_IN)
        canvas.drawBitmap(src, 0f, 0f, paint)
        return out
    }
}
