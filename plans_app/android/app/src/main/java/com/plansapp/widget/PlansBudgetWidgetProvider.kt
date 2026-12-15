package com.plansapp.widget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.widget.RemoteViews
import com.plansapp.MainActivity
import com.plansapp.QuickAddTransactionActivity
import com.plansapp.R
import es.antonborri.home_widget.HomeWidgetProvider

/**
 * Home-screen "big balance + two buttons" widget. Unlike [PlansAppWidgetProvider]
 * this has no native SQLite reads or periodic refresh alarm — the balance only
 * ever changes through a transaction submitted via the app itself (never by
 * another process acting on the DB directly, unlike task completion), so the
 * app pushing fresh data via WidgetBridge.notifyBudgetUpdate() right after
 * every mutation is enough to keep this current.
 */
class PlansBudgetWidgetProvider : HomeWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences,
    ) {
        for (widgetId in appWidgetIds) {
            val views = buildWidgetViews(context, widgetData, widgetId)
            appWidgetManager.updateAppWidget(widgetId, views)
        }
    }

    // Tap on the amount cycles left → spent → added. The mode is per widget
    // and lives in the same prefs file the Flutter side writes the amounts to.
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == ACTION_CYCLE) {
            val widgetId = intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, -1)
            if (widgetId == -1) return
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val next = (prefs.getInt(modeKey(widgetId), 0) + 1) % MODE_COUNT
            prefs.edit().putInt(modeKey(widgetId), next).apply()
            AppWidgetManager.getInstance(context)
                .updateAppWidget(widgetId, buildWidgetViews(context, prefs, widgetId))
            return
        }
        super.onReceive(context, intent)
    }

    companion object {
        private const val PREFS_NAME = "HomeWidgetPreferences"
        private const val ACTION_CYCLE = "com.plansapp.action.BUDGET_CYCLE"
        private const val MODE_COUNT = 3
        private fun modeKey(widgetId: Int) = "widget_budget_mode_$widgetId"

        private fun buildWidgetViews(
            context: Context,
            widgetData: SharedPreferences,
            widgetId: Int,
        ): RemoteViews {
            val views = RemoteViews(context.packageName, R.layout.widget_budget)

            val currencySymbol = widgetData.getString("widget_budget_currency", "₹") ?: "₹"
            val balance = widgetData.getString("widget_budget_balance", "0.00")?.toDoubleOrNull() ?: 0.0
            val spent = widgetData.getString("widget_budget_spent", "0.00")?.toDoubleOrNull() ?: 0.0
            val added = widgetData.getString("widget_budget_added", "0.00")?.toDoubleOrNull() ?: 0.0
            val red = 0xFFF87171.toInt()
            val green = 0xFF4ADE80.toInt()

            val (amount, color, caption) = when (widgetData.getInt(modeKey(widgetId), 0)) {
                1 -> Triple(spent, red, "spent")
                2 -> Triple(added, green, "added")
                else -> Triple(
                    balance,
                    if (balance < 0) red else green,
                    if (balance < 0) "over" else "left",
                )
            }
            views.setTextViewText(R.id.tv_balance, "$currencySymbol${formatAmount(kotlin.math.abs(amount))}")
            views.setTextColor(R.id.tv_balance, color)
            views.setTextViewText(R.id.tv_balance_caption, caption)

            val cycleIntent = Intent(context, PlansBudgetWidgetProvider::class.java).apply {
                action = ACTION_CYCLE
                putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widgetId)
            }
            views.setOnClickPendingIntent(
                R.id.ll_center,
                PendingIntent.getBroadcast(
                    context,
                    widgetId * 100 + 3,
                    cycleIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )

            val openIntent = Intent(context, MainActivity::class.java).apply {
                action = "es.antonborri.home_widget.action.LAUNCH"
                putExtra("action", "open_budget")
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val openPi = PendingIntent.getActivity(
                context,
                widgetId * 100,
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            views.setOnClickPendingIntent(R.id.iv_header_dot, openPi)
            views.setOnClickPendingIntent(R.id.tv_header_title, openPi)
            views.setOnClickPendingIntent(R.id.ll_root, openPi)

            views.setOnClickPendingIntent(
                R.id.btn_expense,
                quickAddPendingIntent(context, widgetId * 100 + 1, "expense"),
            )
            views.setOnClickPendingIntent(
                R.id.btn_money,
                quickAddPendingIntent(context, widgetId * 100 + 2, "topup"),
            )

            return views
        }

        private fun quickAddPendingIntent(context: Context, requestCode: Int, type: String): PendingIntent {
            val intent = Intent(context, QuickAddTransactionActivity::class.java).apply {
                putExtra("transaction_type", type)
                flags = Intent.FLAG_ACTIVITY_NEW_TASK
            }
            return PendingIntent.getActivity(
                context,
                requestCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }

        // Thousands-grouped, 2dp — mirrors lib/shared/helpers/currency.dart's
        // formatCurrency exactly so the widget and the app never disagree.
        private fun formatAmount(amount: Double): String {
            val fixed = String.format(java.util.Locale.US, "%.2f", amount)
            val parts = fixed.split(".")
            val whole = parts[0]
            val decimals = parts[1]
            val grouped = StringBuilder()
            for (i in whole.indices) {
                if (i > 0 && (whole.length - i) % 3 == 0) grouped.append(',')
                grouped.append(whole[i])
            }
            return "$grouped.$decimals"
        }
    }
}
