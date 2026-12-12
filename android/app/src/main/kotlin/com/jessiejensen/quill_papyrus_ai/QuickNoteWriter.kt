package com.jessiejensen.quill_papyrus_ai

import android.content.Context
import android.os.Handler
import android.os.Looper
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

object QuickNoteWriter {
    const val KEY_WORKSPACE_ROOT = "workspace_root"

    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    data class SaveResult(
        val file: File,
        val usedFallbackDir: Boolean
    )

    data class WorkspaceDirResolution(
        val directory: File,
        val usedFallbackDir: Boolean
    )

    fun resolveWorkspaceDirectory(context: Context): WorkspaceDirResolution {
        val prefs = context.getSharedPreferences(QuickNoteAppWidget.PREFS_NAME, Context.MODE_PRIVATE)
        val customPath = prefs.getString(KEY_WORKSPACE_ROOT, null)
        if (!customPath.isNullOrEmpty()) {
            val dir = File(customPath)
            if (dir.exists() && dir.canWrite()) {
                return WorkspaceDirResolution(dir, usedFallbackDir = false)
            }
        }

        // Standard Documents/QuillPapyrus folder on Android
        val standardDir = File("/storage/emulated/0/Documents/QuillPapyrus")
        if ((standardDir.exists() || standardDir.mkdirs()) && standardDir.canWrite()) {
            return WorkspaceDirResolution(standardDir, usedFallbackDir = false)
        }

        // Fallback to app external files dir or internal files dir
        val fallback = context.getExternalFilesDir(null) ?: context.filesDir
        return WorkspaceDirResolution(fallback, usedFallbackDir = true)
    }

    fun getWorkspaceDirectory(context: Context): File = resolveWorkspaceDirectory(context).directory

    fun saveQuickNote(context: Context, text: String, titleSuffix: String = ""): SaveResult? {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return null

        return try {
            val resolution = resolveWorkspaceDirectory(context)
            val quickNotesDir = File(resolution.directory, "QuickNotes")
            if (!quickNotesDir.exists()) {
                quickNotesDir.mkdirs()
            }

            val now = Date()
            val dateFormat = SimpleDateFormat("yyyy-MM-dd", Locale.US)
            val timeFormat = SimpleDateFormat("HH:mm", Locale.US)
            val fileTimeFormat = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US)

            val dateStr = dateFormat.format(now)
            val timeStr = timeFormat.format(now)
            val fileStamp = fileTimeFormat.format(now)

            // Guard against filename collisions when saving multiple notes within the same second
            var file = File(quickNotesDir, "Note_$fileStamp.md")
            var suffix = 1
            while (file.exists()) {
                file = File(quickNotesDir, "Note_${fileStamp}_$suffix.md")
                suffix++
            }

            val displayTitle = if (titleSuffix.isNotBlank()) {
                "Quick Note - $titleSuffix"
            } else {
                "Quick Note - $dateStr $timeStr"
            }
            val markdown = """---
title: $displayTitle
tags: [quicknote, inbox]
date: $dateStr $timeStr
---

$trimmed
"""

            file.writeText(markdown)

            updateWidgetPreview(
                context = context,
                title = "Quick Note ($timeStr)",
                snippet = extractSnippet(trimmed, "Note created at $timeStr"),
                filePath = file.absolutePath
            )

            SaveResult(file = file, usedFallbackDir = resolution.usedFallbackDir)
        } catch (e: Exception) {
            e.printStackTrace()
            null
        }
    }

    fun appendToDailyNote(context: Context, text: String): SaveResult? {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return null

        return try {
            val resolution = resolveWorkspaceDirectory(context)
            val root = resolution.directory
            var dailyDir = File(root, "Daily-Logs")
            val legacyDailyDir = File(root, "Daily")
            if (!dailyDir.exists() && legacyDailyDir.exists()) {
                dailyDir = legacyDailyDir
            } else if (!dailyDir.exists()) {
                dailyDir.mkdirs()
            }

            val now = Date()
            val isoDate = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(now)
            val mmddyy = SimpleDateFormat("MM-dd-yy", Locale.US).format(now)
            val readableDate = SimpleDateFormat("MMMM d, yyyy", Locale.US).format(now)
            val blockTime = SimpleDateFormat("hh:mm a", Locale.US).format(now)

            val isoFile = File(dailyDir, "$isoDate.md")
            val targetFile = if (isoFile.exists()) isoFile else File(dailyDir, "$mmddyy.md")

            if (!targetFile.exists()) {
                val initialContent = """---
date: $isoDate
sources: [native]
tags: [daily, journal]
---

# Daily Scratchpad — $readableDate

## $blockTime - Quick Capture
$trimmed
"""
                targetFile.writeText(initialContent)
            } else {
                val existing = targetFile.readText()
                val separator = when {
                    existing.endsWith("\n\n") -> ""
                    existing.endsWith("\n") -> "\n"
                    else -> "\n\n"
                }
                val newBlock = """---
## $blockTime - Quick Capture
$trimmed
"""
                targetFile.writeText("$existing$separator$newBlock")
            }

            updateWidgetPreview(
                context = context,
                title = "Daily Note ($isoDate)",
                snippet = extractSnippet(trimmed, "Appended at $blockTime"),
                filePath = targetFile.absolutePath
            )

            SaveResult(file = targetFile, usedFallbackDir = resolution.usedFallbackDir)
        } catch (e: Exception) {
            e.printStackTrace()
            null
        }
    }

    fun saveQuickNoteAsync(
        context: Context,
        text: String,
        titleSuffix: String = "",
        onComplete: (SaveResult?) -> Unit
    ) {
        val appContext = context.applicationContext
        ioExecutor.execute {
            val result = saveQuickNote(appContext, text, titleSuffix)
            mainHandler.post { onComplete(result) }
        }
    }

    fun appendToDailyNoteAsync(
        context: Context,
        text: String,
        onComplete: (SaveResult?) -> Unit
    ) {
        val appContext = context.applicationContext
        ioExecutor.execute {
            val result = appendToDailyNote(appContext, text)
            mainHandler.post { onComplete(result) }
        }
    }

    fun runInBackground(block: () -> Unit) {
        ioExecutor.execute(block)
    }

    private fun extractSnippet(text: String, fallback: String): String {
        val firstLine = text.lines().firstOrNull { it.isNotBlank() }?.trim() ?: fallback
        return if (firstLine.length > 90) firstLine.take(87) + "..." else firstLine
    }

    private fun updateWidgetPreview(
        context: Context,
        title: String,
        snippet: String,
        filePath: String
    ) {
        val prefs = context.getSharedPreferences(QuickNoteAppWidget.PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit()
            .putString(QuickNoteAppWidget.KEY_RECENT_TITLE, title)
            .putString(QuickNoteAppWidget.KEY_RECENT_SNIPPET, snippet)
            .putString(QuickNoteAppWidget.KEY_RECENT_FILE_PATH, filePath)
            .apply()
        QuickNoteAppWidget.updateAllWidgets(context)
    }
}
