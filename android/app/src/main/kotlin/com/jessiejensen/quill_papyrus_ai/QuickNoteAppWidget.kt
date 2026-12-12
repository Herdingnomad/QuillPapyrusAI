package com.jessiejensen.quill_papyrus_ai

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.SizeF
import android.widget.RemoteViews

class QuickNoteAppWidget : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        for (appWidgetId in appWidgetIds) {
            updateAppWidget(context, appWidgetManager, appWidgetId)
        }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetId: Int,
        newOptions: Bundle
    ) {
        super.onAppWidgetOptionsChanged(context, appWidgetManager, appWidgetId, newOptions)
        updateAppWidget(context, appWidgetManager, appWidgetId, newOptions)
    }

    companion object {
        const val PREFS_NAME = "quill_papyrus_widget_prefs"
        const val KEY_RECENT_TITLE = "recent_title"
        const val KEY_RECENT_SNIPPET = "recent_snippet"
        const val KEY_RECENT_FILE_PATH = "recent_file_path"

        // Synced Atelier theme color keys (ARGB ints)
        const val KEY_THEME_ENABLED = "widget_theme_synced"
        const val KEY_THEME_BG = "widget_theme_bg"
        const val KEY_THEME_SURFACE = "widget_theme_surface"
        const val KEY_THEME_FG = "widget_theme_fg"
        const val KEY_THEME_FG_MUTED = "widget_theme_fg_muted"
        const val KEY_THEME_ACCENT = "widget_theme_accent"
        const val KEY_THEME_ACCENT_SECONDARY = "widget_theme_accent_secondary"
        const val KEY_THEME_ON_ACCENT = "widget_theme_on_accent"

        private const val COMPACT_HEIGHT_THRESHOLD_DP = 105

        fun updateAppWidget(
            context: Context,
            appWidgetManager: AppWidgetManager,
            appWidgetId: Int,
            options: Bundle? = null
        ) {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val recentTitle = prefs.getString(
                KEY_RECENT_TITLE,
                context.getString(R.string.widget_recent_default_title)
            ) ?: context.getString(R.string.widget_recent_default_title)
            val recentSnippet = prefs.getString(
                KEY_RECENT_SNIPPET,
                context.getString(R.string.widget_recent_default_snippet)
            ) ?: context.getString(R.string.widget_recent_default_snippet)
            val recentFilePath = prefs.getString(KEY_RECENT_FILE_PATH, null)

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val compactViews = buildRemoteViews(
                    context = context,
                    layoutId = R.layout.widget_quick_note_compact,
                    recentTitle = recentTitle,
                    recentSnippet = recentSnippet,
                    recentFilePath = recentFilePath,
                    prefs = prefs,
                    isCompact = true
                )
                val fullViews = buildRemoteViews(
                    context = context,
                    layoutId = R.layout.widget_quick_note,
                    recentTitle = recentTitle,
                    recentSnippet = recentSnippet,
                    recentFilePath = recentFilePath,
                    prefs = prefs,
                    isCompact = false
                )
                val viewMapping = mapOf(
                    SizeF(220f, 56f) to compactViews,
                    SizeF(250f, 110f) to fullViews
                )
                appWidgetManager.updateAppWidget(appWidgetId, RemoteViews(viewMapping))
            } else {
                val widgetOptions = options ?: appWidgetManager.getAppWidgetOptions(appWidgetId)
                val minHeight = widgetOptions.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 110)
                val isCompact = minHeight in 1 until COMPACT_HEIGHT_THRESHOLD_DP
                val layoutId = if (isCompact) {
                    R.layout.widget_quick_note_compact
                } else {
                    R.layout.widget_quick_note
                }
                val views = buildRemoteViews(
                    context = context,
                    layoutId = layoutId,
                    recentTitle = recentTitle,
                    recentSnippet = recentSnippet,
                    recentFilePath = recentFilePath,
                    prefs = prefs,
                    isCompact = isCompact
                )
                appWidgetManager.updateAppWidget(appWidgetId, views)
            }
        }

        private fun buildRemoteViews(
            context: Context,
            layoutId: Int,
            recentTitle: String,
            recentSnippet: String,
            recentFilePath: String?,
            prefs: android.content.SharedPreferences,
            isCompact: Boolean
        ): RemoteViews {
            val views = RemoteViews(context.packageName, layoutId)

            // Quick Capture floating dialog
            val quickCaptureIntent = Intent(context, QuickCaptureActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val quickCapturePendingIntent = PendingIntent.getActivity(
                context,
                1001,
                quickCaptureIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.widget_tap_to_type_bar, quickCapturePendingIntent)

            // Daily Note deep link
            val dailyNoteIntent = Intent(context, MainActivity::class.java).apply {
                action = Intent.ACTION_VIEW
                data = Uri.parse("quillpapyrus://daily-note")
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val dailyNotePendingIntent = PendingIntent.getActivity(
                context,
                1002,
                dailyNoteIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.btn_widget_daily_note, dailyNotePendingIntent)

            // Voice Note deep link
            val voiceNoteIntent = Intent(context, MainActivity::class.java).apply {
                action = Intent.ACTION_VIEW
                data = Uri.parse("quillpapyrus://voice-note")
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val voiceNotePendingIntent = PendingIntent.getActivity(
                context,
                1004,
                voiceNoteIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.btn_widget_voice_note, voiceNotePendingIntent)

            // Open App (header icon / title)
            val openAppIntent = Intent(context, MainActivity::class.java).apply {
                action = Intent.ACTION_VIEW
                data = Uri.parse("quillpapyrus://open")
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val openAppPendingIntent = PendingIntent.getActivity(
                context,
                1003,
                openAppIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.widget_app_icon, openAppPendingIntent)

            if (!isCompact) {
                views.setTextViewText(R.id.tv_widget_recent_title, recentTitle)
                views.setTextViewText(R.id.tv_widget_recent_snippet, recentSnippet)
                views.setOnClickPendingIntent(R.id.widget_header_title, openAppPendingIntent)

                // Open the specific recent note if a file path was recorded
                val recentUri = if (!recentFilePath.isNullOrBlank()) {
                    Uri.Builder()
                        .scheme("quillpapyrus")
                        .authority("open-file")
                        .appendQueryParameter("path", recentFilePath)
                        .build()
                } else {
                    Uri.parse("quillpapyrus://open")
                }
                val openRecentIntent = Intent(context, MainActivity::class.java).apply {
                    action = Intent.ACTION_VIEW
                    data = recentUri
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                }
                val openRecentPendingIntent = PendingIntent.getActivity(
                    context,
                    1005,
                    openRecentIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
                views.setOnClickPendingIntent(R.id.widget_recent_card, openRecentPendingIntent)
            }

            // Apply synced Atelier theme colors if available
            if (prefs.getBoolean(KEY_THEME_ENABLED, false)) {
                applySyncedTheme(views, prefs, isCompact)
            }

            return views
        }

        private fun applySyncedTheme(
            views: RemoteViews,
            prefs: android.content.SharedPreferences,
            isCompact: Boolean
        ) {
            val bg = prefs.getInt(KEY_THEME_BG, 0)
            val surface = prefs.getInt(KEY_THEME_SURFACE, 0)
            val fg = prefs.getInt(KEY_THEME_FG, 0)
            val fgMuted = prefs.getInt(KEY_THEME_FG_MUTED, 0)
            val accent = prefs.getInt(KEY_THEME_ACCENT, 0)
            val accentSecondary = prefs.getInt(KEY_THEME_ACCENT_SECONDARY, 0)
            val onAccent = prefs.getInt(KEY_THEME_ON_ACCENT, 0)

            if (bg == 0 || fg == 0) return

            views.setTextColor(R.id.tv_widget_tap_placeholder, fgMuted)
            views.setInt(R.id.iv_widget_daily_icon, "setColorFilter", accentSecondary)
            views.setInt(R.id.iv_widget_voice_icon, "setColorFilter", accent)
            views.setInt(R.id.iv_widget_type_icon, "setColorFilter", accentSecondary)

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                views.setColorStateList(R.id.widget_root, "setBackgroundTintList", ColorStateList.valueOf(bg))
                views.setColorStateList(R.id.widget_tap_to_type_bar, "setBackgroundTintList", ColorStateList.valueOf(surface))
                views.setColorStateList(R.id.btn_widget_daily_note, "setBackgroundTintList", ColorStateList.valueOf(surface))
                views.setColorStateList(R.id.btn_widget_voice_note, "setBackgroundTintList", ColorStateList.valueOf(surface))
            }

            if (!isCompact) {
                views.setTextColor(R.id.widget_header_title, fg)
                views.setTextColor(R.id.tv_widget_daily_label, accentSecondary)
                views.setTextColor(R.id.tv_widget_voice_label, accent)
                views.setTextColor(R.id.tv_widget_type_cta_label, onAccent)
                views.setInt(R.id.iv_widget_type_cta_icon, "setColorFilter", onAccent)
                views.setTextColor(R.id.tv_widget_recent_title, fg)
                views.setTextColor(R.id.tv_widget_recent_snippet, fgMuted)

                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    views.setColorStateList(R.id.widget_type_cta_pill, "setBackgroundTintList", ColorStateList.valueOf(accent))
                    views.setColorStateList(R.id.widget_recent_card, "setBackgroundTintList", ColorStateList.valueOf(surface))
                }
            }
        }

        fun updateAllWidgets(context: Context) {
            val appWidgetManager = AppWidgetManager.getInstance(context)
            val thisWidget = ComponentName(context, QuickNoteAppWidget::class.java)
            val allWidgetIds = appWidgetManager.getAppWidgetIds(thisWidget)
            for (id in allWidgetIds) {
                updateAppWidget(context, appWidgetManager, id)
            }
        }
    }
}
