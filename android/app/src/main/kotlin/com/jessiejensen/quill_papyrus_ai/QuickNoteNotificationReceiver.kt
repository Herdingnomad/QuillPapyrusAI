package com.jessiejensen.quill_papyrus_ai

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.widget.Toast
import androidx.core.app.RemoteInput

class QuickNoteNotificationReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            QuickNoteNotificationHelper.ACTION_SUBMIT_NOTE -> {
                val remoteInput = RemoteInput.getResultsFromIntent(intent)
                val text = remoteInput?.getCharSequence(QuickNoteNotificationHelper.KEY_QUICK_NOTE_INPUT)?.toString()?.trim()

                if (!text.isNullOrEmpty()) {
                    val pendingResult = goAsync()
                    val appContext = context.applicationContext
                    val mainHandler = Handler(Looper.getMainLooper())
                    QuickNoteWriter.runInBackground {
                        try {
                            val saved = QuickNoteWriter.saveQuickNote(appContext, text)
                            mainHandler.post {
                                if (saved != null) {
                                    val toastRes = if (saved.usedFallbackDir) {
                                        R.string.quick_capture_saved_fallback_toast
                                    } else {
                                        R.string.quick_capture_saved_quick_toast
                                    }
                                    Toast.makeText(appContext, toastRes, Toast.LENGTH_SHORT).show()
                                    val snippet = text.lines().firstOrNull { it.isNotBlank() } ?: text
                                    val preview = if (snippet.length > 25) snippet.take(22) + "..." else snippet
                                    QuickNoteNotificationHelper.showQuickNoteNotification(appContext, "Saved: $preview")
                                } else {
                                    Toast.makeText(appContext, R.string.quick_capture_failed_toast, Toast.LENGTH_SHORT).show()
                                }
                            }
                        } finally {
                            pendingResult.finish()
                        }
                    }
                }
            }
            QuickNoteNotificationHelper.ACTION_DISMISS_NOTIFICATION -> {
                QuickNoteNotificationHelper.cancelNotification(context)
            }
        }
    }
}
