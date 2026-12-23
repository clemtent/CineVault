package com.cinevault.cinevault

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.graphics.BitmapFactory
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetProvider

/** Base des widgets : affiche le PNG (carte glass rendue par Flutter) sous [imageKey]. */
abstract class GlassImageWidget : HomeWidgetProvider() {
    abstract val imageKey: String
    abstract val reqBase: Int
    open val fileKey: String? = null

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences
    ) {
        appWidgetIds.forEach { id ->
            val views = RemoteViews(context.packageName, R.layout.widget_image)
            val path = widgetData.getString(imageKey, null)
            if (!path.isNullOrEmpty()) {
                try {
                    BitmapFactory.decodeFile(path)?.let { views.setImageViewBitmap(R.id.wi_image, it) }
                } catch (_: Exception) {}
            }
            val file = fileKey?.let { widgetData.getString(it, "") } ?: ""
            views.setOnClickPendingIntent(R.id.wi_root, WidgetUtils.openApp(context, reqBase + id, file))
            appWidgetManager.updateAppWidget(id, views)
        }
    }
}
