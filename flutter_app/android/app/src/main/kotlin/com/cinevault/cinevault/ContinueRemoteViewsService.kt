package com.cinevault.cinevault

import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import es.antonborri.home_widget.HomeWidgetPlugin

/** Fournit les cartes « Continuer » à la pile (StackView). */
class ContinueRemoteViewsService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory =
        ContinueFactory(applicationContext)
}

class ContinueFactory(private val context: Context) : RemoteViewsService.RemoteViewsFactory {
    private var count = 0

    private fun data() = HomeWidgetPlugin.getData(context)

    override fun onCreate() {}
    override fun onDataSetChanged() { count = data().getInt("cw_count", 0) }
    override fun getCount(): Int = count

    override fun getViewAt(i: Int): RemoteViews {
        val rv = RemoteViews(context.packageName, R.layout.widget_stack_item)
        val d = data()
        val path = d.getString("cw_img_$i", null)
        if (!path.isNullOrEmpty()) {
            try {
                BitmapFactory.decodeFile(path)?.let { rv.setImageViewBitmap(R.id.cw_item_img, it) }
            } catch (_: Exception) {}
        }
        // Clic sur la carte → reprend la lecture (URI deep-link).
        val uri = d.getString("cw_uri_$i", "") ?: ""
        val fill = Intent()
        if (uri.isNotEmpty()) fill.data = Uri.parse(uri)
        rv.setOnClickFillInIntent(R.id.cw_item_root, fill)
        return rv
    }

    override fun getLoadingView(): RemoteViews? = null
    override fun getViewTypeCount(): Int = 1
    override fun getItemId(i: Int): Long = i.toLong()
    override fun hasStableIds(): Boolean = true
    override fun onDestroy() {}
}
