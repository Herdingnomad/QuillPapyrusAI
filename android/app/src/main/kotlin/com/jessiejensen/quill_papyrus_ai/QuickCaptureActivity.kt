package com.jessiejensen.quill_papyrus_ai

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.content.res.ColorStateList
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.TextView
import android.widget.Toast

class QuickCaptureActivity : Activity() {

    companion object {
        private const val KEY_DRAFT_TEXT = "quick_capture_draft_text"
        private const val KEY_TARGET_DAILY = "quick_capture_target_daily"
    }

    private lateinit var etQuickNote: EditText
    private lateinit var tvSubtitle: TextView
    private lateinit var btnTargetQuick: TextView
    private lateinit var btnTargetDaily: TextView
    private lateinit var btnSave: TextView
    private lateinit var btnOpenApp: TextView

    private var targetDaily: Boolean = false
    private var isSaving: Boolean = false
    private var draftClearedExplicitly: Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_quick_capture)

        window.setLayout(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT
        )

        etQuickNote = findViewById(R.id.et_quick_note)
        tvSubtitle = findViewById(R.id.tv_quick_capture_subtitle)
        btnTargetQuick = findViewById(R.id.btn_target_quick)
        btnTargetDaily = findViewById(R.id.btn_target_daily)
        btnSave = findViewById(R.id.btn_save_note)
        btnOpenApp = findViewById(R.id.btn_open_app)
        val btnClose = findViewById<ImageButton>(R.id.btn_quick_cancel)

        val prefs = getSharedPreferences(QuickNoteAppWidget.PREFS_NAME, Context.MODE_PRIVATE)
        targetDaily = prefs.getBoolean(KEY_TARGET_DAILY, false)
        val savedDraft = prefs.getString(KEY_DRAFT_TEXT, "") ?: ""
        if (savedDraft.isNotEmpty()) {
            etQuickNote.setText(savedDraft)
            etQuickNote.setSelection(savedDraft.length)
        }

        applySyncedThemeIfAvailable()
        updateTargetToggleUi()

        btnTargetQuick.setOnClickListener {
            if (!targetDaily) return@setOnClickListener
            targetDaily = false
            prefs.edit().putBoolean(KEY_TARGET_DAILY, false).apply()
            updateTargetToggleUi()
        }

        btnTargetDaily.setOnClickListener {
            if (targetDaily) return@setOnClickListener
            targetDaily = true
            prefs.edit().putBoolean(KEY_TARGET_DAILY, true).apply()
            updateTargetToggleUi()
        }

        btnClose.setOnClickListener {
            handleExplicitClose()
        }

        btnSave.setOnClickListener {
            if (isSaving) return@setOnClickListener
            val text = etQuickNote.text.toString().trim()
            if (text.isEmpty()) {
                Toast.makeText(this, R.string.quick_capture_empty_toast, Toast.LENGTH_SHORT).show()
                return@setOnClickListener
            }

            setSavingState(true)
            saveCurrentNote(text) { result ->
                if (isFinishing || isDestroyed) return@saveCurrentNote
                setSavingState(false)
                if (result != null) {
                    clearDraft()
                    val msgRes = when {
                        result.usedFallbackDir -> R.string.quick_capture_saved_fallback_toast
                        targetDaily -> R.string.quick_capture_saved_daily_toast
                        else -> R.string.quick_capture_saved_quick_toast
                    }
                    Toast.makeText(this, msgRes, Toast.LENGTH_SHORT).show()
                    dismissAndClose()
                } else {
                    Toast.makeText(this, R.string.quick_capture_failed_toast, Toast.LENGTH_SHORT).show()
                }
            }
        }

        btnOpenApp.setOnClickListener {
            if (isSaving) return@setOnClickListener
            val text = etQuickNote.text.toString().trim()
            if (text.isNotEmpty()) {
                setSavingState(true)
                saveCurrentNote(text) { result ->
                    if (isFinishing || isDestroyed) return@saveCurrentNote
                    setSavingState(false)
                    if (result != null) {
                        clearDraft()
                        val openUri = Uri.Builder()
                            .scheme("quillpapyrus")
                            .authority("open-file")
                            .appendQueryParameter("path", result.file.absolutePath)
                            .build()
                        launchMainApp(openUri)
                        dismissAndClose()
                    } else {
                        Toast.makeText(this, R.string.quick_capture_failed_toast, Toast.LENGTH_SHORT).show()
                    }
                }
            } else {
                val fallbackUri = Uri.parse(
                    if (targetDaily) "quillpapyrus://daily-note" else "quillpapyrus://quick-note"
                )
                launchMainApp(fallbackUri)
                dismissAndClose()
            }
        }

        // Auto-focus input and reliably show soft keyboard
        etQuickNote.requestFocus()
        etQuickNote.post {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                window.insetsController?.show(WindowInsets.Type.ime())
            } else {
                val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
                imm?.showSoftInput(etQuickNote, InputMethodManager.SHOW_IMPLICIT)
            }
        }
    }

    override fun onPause() {
        super.onPause()
        if (!draftClearedExplicitly && !isSaving) {
            val currentText = etQuickNote.text.toString()
            val prefs = getSharedPreferences(QuickNoteAppWidget.PREFS_NAME, Context.MODE_PRIVATE)
            prefs.edit().putString(KEY_DRAFT_TEXT, currentText).apply()
            if (currentText.trim().isNotEmpty() && isFinishing) {
                Toast.makeText(this, R.string.quick_capture_draft_saved_toast, Toast.LENGTH_SHORT).show()
            }
        }
    }

    private fun handleExplicitClose() {
        val text = etQuickNote.text.toString().trim()
        if (text.isEmpty()) {
            clearDraft()
            dismissAndClose()
            return
        }

        AlertDialog.Builder(this)
            .setTitle(R.string.quick_capture_discard_title)
            .setMessage(R.string.quick_capture_discard_message)
            .setPositiveButton(R.string.quick_capture_keep_draft) { _, _ ->
                dismissAndClose()
            }
            .setNegativeButton(R.string.quick_capture_discard) { _, _ ->
                clearDraft()
                dismissAndClose()
            }
            .setNeutralButton(android.R.string.cancel, null)
            .show()
    }

    private fun saveCurrentNote(text: String, onComplete: (QuickNoteWriter.SaveResult?) -> Unit) {
        if (targetDaily) {
            QuickNoteWriter.appendToDailyNoteAsync(this, text, onComplete)
        } else {
            QuickNoteWriter.saveQuickNoteAsync(this, text, onComplete = onComplete)
        }
    }

    private fun setSavingState(saving: Boolean) {
        isSaving = saving
        btnSave.isEnabled = !saving
        btnOpenApp.isEnabled = !saving
        btnSave.setText(if (saving) R.string.quick_capture_saving else R.string.quick_capture_save)
    }

    private fun clearDraft() {
        draftClearedExplicitly = true
        val prefs = getSharedPreferences(QuickNoteAppWidget.PREFS_NAME, Context.MODE_PRIVATE)
        prefs.edit().remove(KEY_DRAFT_TEXT).apply()
    }

    private fun launchMainApp(uri: Uri) {
        val intent = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            data = uri
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        startActivity(intent)
    }

    private fun updateTargetToggleUi() {
        tvSubtitle.setText(
            if (targetDaily) R.string.quick_capture_subtitle_daily
            else R.string.quick_capture_subtitle_quick
        )

        val prefs = getSharedPreferences(QuickNoteAppWidget.PREFS_NAME, Context.MODE_PRIVATE)
        val hasSynced = prefs.getBoolean(QuickNoteAppWidget.KEY_THEME_ENABLED, false)
        val activeBg = if (hasSynced) prefs.getInt(QuickNoteAppWidget.KEY_THEME_ACCENT, getColor(R.color.widget_accent_primary)) else getColor(R.color.widget_accent_primary)
        val activeFg = if (hasSynced) prefs.getInt(QuickNoteAppWidget.KEY_THEME_ON_ACCENT, getColor(R.color.widget_on_accent)) else getColor(R.color.widget_on_accent)
        val inactiveBg = if (hasSynced) prefs.getInt(QuickNoteAppWidget.KEY_THEME_SURFACE, getColor(R.color.widget_surface_elevated)) else getColor(R.color.widget_surface_elevated)
        val inactiveFg = if (hasSynced) prefs.getInt(QuickNoteAppWidget.KEY_THEME_FG_MUTED, getColor(R.color.widget_fg_muted)) else getColor(R.color.widget_fg_muted)

        if (targetDaily) {
            btnTargetDaily.setBackgroundResource(R.drawable.bg_btn_save)
            btnTargetDaily.backgroundTintList = ColorStateList.valueOf(activeBg)
            btnTargetDaily.setTextColor(activeFg)

            btnTargetQuick.setBackgroundResource(R.drawable.bg_btn_secondary)
            btnTargetQuick.backgroundTintList = ColorStateList.valueOf(inactiveBg)
            btnTargetQuick.setTextColor(inactiveFg)
        } else {
            btnTargetQuick.setBackgroundResource(R.drawable.bg_btn_save)
            btnTargetQuick.backgroundTintList = ColorStateList.valueOf(activeBg)
            btnTargetQuick.setTextColor(activeFg)

            btnTargetDaily.setBackgroundResource(R.drawable.bg_btn_secondary)
            btnTargetDaily.backgroundTintList = ColorStateList.valueOf(inactiveBg)
            btnTargetDaily.setTextColor(inactiveFg)
        }
    }

    private fun applySyncedThemeIfAvailable() {
        val prefs = getSharedPreferences(QuickNoteAppWidget.PREFS_NAME, Context.MODE_PRIVATE)
        if (!prefs.getBoolean(QuickNoteAppWidget.KEY_THEME_ENABLED, false)) return

        val bg = prefs.getInt(QuickNoteAppWidget.KEY_THEME_BG, 0)
        val surface = prefs.getInt(QuickNoteAppWidget.KEY_THEME_SURFACE, 0)
        val fg = prefs.getInt(QuickNoteAppWidget.KEY_THEME_FG, 0)
        val fgMuted = prefs.getInt(QuickNoteAppWidget.KEY_THEME_FG_MUTED, 0)
        val accent = prefs.getInt(QuickNoteAppWidget.KEY_THEME_ACCENT, 0)
        val accentSecondary = prefs.getInt(QuickNoteAppWidget.KEY_THEME_ACCENT_SECONDARY, 0)
        val onAccent = prefs.getInt(QuickNoteAppWidget.KEY_THEME_ON_ACCENT, 0)
        if (bg == 0 || fg == 0) return

        findViewById<View>(R.id.quick_capture_root).backgroundTintList = ColorStateList.valueOf(bg)
        findViewById<TextView>(R.id.tv_quick_capture_title).setTextColor(fg)
        tvSubtitle.setTextColor(fgMuted)
        findViewById<ImageView>(R.id.iv_quick_capture_icon).imageTintList = ColorStateList.valueOf(accentSecondary)
        findViewById<ImageButton>(R.id.btn_quick_cancel).imageTintList = ColorStateList.valueOf(fgMuted)

        etQuickNote.backgroundTintList = ColorStateList.valueOf(surface)
        etQuickNote.setTextColor(fg)
        etQuickNote.setHintTextColor(fgMuted)

        btnOpenApp.backgroundTintList = ColorStateList.valueOf(surface)
        btnOpenApp.setTextColor(accentSecondary)

        btnSave.backgroundTintList = ColorStateList.valueOf(accent)
        btnSave.setTextColor(onAccent)
    }

    private fun dismissAndClose() {
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
        imm?.hideSoftInputFromWindow(etQuickNote.windowToken, 0)
        finish()
        overridePendingTransition(0, 0)
    }
}
