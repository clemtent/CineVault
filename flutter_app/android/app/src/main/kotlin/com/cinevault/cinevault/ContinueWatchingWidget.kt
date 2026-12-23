package com.cinevault.cinevault

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.RemoteViews

/** Widget « Continuer à regarder » : PILE (StackView) de tous les titres en cours,
 *  qu'on fait DÉFILER, chaque carte reprenant réellement la lecture (deep-link). */
class ContinueWatchingWidget : AppWidgetProvider() {

    override fun onUpdate(context: Context, mgr: AppWidgetManager, ids: IntArray) {
        ids.forEach { id ->
            val views = RemoteViews(context.packageName, R.layout.continue_collection)

            // Adaptateur : la pile lit les cartes via le service.
            val svc = Intent(context, ContinueRemoteViewsService::class.java)
            svc.putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
            svc.data = Uri.parse(svc.toUri(Intent.URI_INTENT_SCHEME))   // unique par widget
            views.setRemoteAdapter(R.id.cw_stack, svc)
            views.setEmptyView(R.id.cw_stack, R.id.cw_empty)

            // Template de clic (resume) — MUTABLE pour que le fill-in pose l'URI.
            val tmpl = Intent(context, MainActivity::class.java)
                .setAction("es.antonborri.home_widget.action.LAUNCH")
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
            views.setPendingIntentTemplate(R.id.cw_stack, PendingIntent.getActivity(context, id, tmpl, flags))

            mgr.updateAppWidget(id, views)
            mgr.notifyAppWidgetViewDataChanged(id, R.id.cw_stack)   // recharge les cartes
        }
    }
}
