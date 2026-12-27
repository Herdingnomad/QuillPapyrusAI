package com.jessiejensen.quill_papyrus_ai

import android.app.Activity
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.provider.Settings
import android.view.WindowInsets
import androidx.core.content.FileProvider
import com.google.mlkit.vision.documentscanner.GmsDocumentScannerOptions
import com.google.mlkit.vision.documentscanner.GmsDocumentScannerOptions.RESULT_FORMAT_JPEG
import com.google.mlkit.vision.documentscanner.GmsDocumentScannerOptions.RESULT_FORMAT_PDF
import com.google.mlkit.vision.documentscanner.GmsDocumentScannerOptions.SCANNER_MODE_FULL
import com.google.mlkit.vision.documentscanner.GmsDocumentScanning
import com.google.mlkit.vision.documentscanner.GmsDocumentScanningResult
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    companion object {
        private const val SCANNER_REQUEST_CODE = 4040
        private const val CAMERA_PHOTO_REQUEST_CODE = 4041
    }

    private val STORAGE_CHANNEL = "com.jessiejensen.quill_papyrus_ai/storage_permissions"
    private val WIDGET_CHANNEL = "com.jessiejensen.quill_papyrus_ai/widget"
    private val DEVICE_CHANNEL = "com.jessiejensen.quill_papyrus_ai/device_mode"
    private val SCANNER_CHANNEL = "com.jessiejensen.quill_papyrus_ai/document_scanner"
    private val SHARE_CHANNEL = "com.jessiejensen.quill_papyrus_ai/share"

    private var widgetChannel: MethodChannel? = null
    private var deviceChannel: MethodChannel? = null
    private var pendingActionUri: String? = null
    private var scannerCallback: MethodChannel.Result? = null
    private var cameraPhotoCallback: MethodChannel.Result? = null
    private var pendingCameraPhotoFile: File? = null
    private var liteRtLmBridge: LiteRtLmBridge? = null

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == SCANNER_REQUEST_CODE) {
            val callback = scannerCallback
            scannerCallback = null
            if (resultCode == Activity.RESULT_OK && data != null) {
                val gmsResult = GmsDocumentScanningResult.fromActivityResultIntent(data)
                val pdfUri = gmsResult?.pdf?.uri
                if (pdfUri != null) {
                    try {
                        val time = System.currentTimeMillis()
                        val destFile = File(cacheDir, "scan_${time}.pdf")
                        contentResolver.openInputStream(pdfUri)?.use { input ->
                            destFile.outputStream().use { output ->
                                input.copyTo(output)
                            }
                        }
                        callback?.success(destFile.absolutePath)
                    } catch (e: Exception) {
                        callback?.error("SCAN_READ_FAILED", "Failed to cache scanned PDF: ${e.message}", null)
                    }
                } else {
                    callback?.error("NO_PDF", "No PDF was returned from document scanner", null)
                }
            } else {
                callback?.success(null)
            }
        } else if (requestCode == CAMERA_PHOTO_REQUEST_CODE) {
            val callback = cameraPhotoCallback
            val photoFile = pendingCameraPhotoFile
            cameraPhotoCallback = null
            pendingCameraPhotoFile = null
            if (resultCode == Activity.RESULT_OK && photoFile != null && photoFile.exists() && photoFile.length() > 0) {
                callback?.success(photoFile.absolutePath)
            } else {
                try { photoFile?.delete() } catch (_: Exception) {}
                callback?.success(null)
            }
        }
    }

    private fun isDeXMode(): Boolean {
        val config = resources.configuration
        try {
            val configClass = config.javaClass
            val semDesktopModeEnabled = configClass.getField("SEM_DESKTOP_MODE_ENABLED").getInt(configClass)
            val semDesktopMode = configClass.getField("semDesktopModeEnabled").getInt(config)
            if (semDesktopMode == semDesktopModeEnabled) return true
        } catch (_: Exception) {}

        val uiModeManager = getSystemService(Context.UI_MODE_SERVICE) as? android.app.UiModeManager
        if (uiModeManager?.currentModeType == 8 /* Configuration.UI_MODE_TYPE_DESKTOP */) {
            return true
        }
        val configStr = config.toString()
        return configStr.contains("desk-mode=enabled") || configStr.contains("semDesktopModeEnabled=1")
    }

    private fun isMultiWindow(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            isInMultiWindowMode
        } else {
            false
        }
    }

    private fun notifyDeviceModeChanged() {
        val map = mapOf(
            "isDeX" to isDeXMode(),
            "isMultiWindow" to isMultiWindow()
        )
        deviceChannel?.invokeMethod("onDeviceModeChanged", map)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIntent(intent)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.decorView.setOnApplyWindowInsetsListener { view, insets ->
                if (isMultiWindow() || isDeXMode()) {
                    val statusBarInsets = insets.getInsets(WindowInsets.Type.statusBars())
                    if (statusBarInsets.top > 0) {
                        val newInsets = WindowInsets.Builder(insets)
                            .setInsets(
                                WindowInsets.Type.statusBars(),
                                android.graphics.Insets.of(statusBarInsets.left, 0, statusBarInsets.right, statusBarInsets.bottom)
                            )
                            .build()
                        view.onApplyWindowInsets(newInsets)
                    } else {
                        view.onApplyWindowInsets(insets)
                    }
                } else {
                    view.onApplyWindowInsets(insets)
                }
            }
        }
    }

    override fun onMultiWindowModeChanged(isInMultiWindowMode: Boolean, newConfig: Configuration?) {
        super.onMultiWindowModeChanged(isInMultiWindowMode, newConfig)
        notifyDeviceModeChanged()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        notifyDeviceModeChanged()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(intent: Intent?) {
        val dataUri = intent?.dataString
        if (!dataUri.isNullOrEmpty()) {
            val channel = widgetChannel
            if (channel != null) {
                pendingActionUri = null
                channel.invokeMethod("onActionReceived", dataUri)
            } else {
                pendingActionUri = dataUri
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, STORAGE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "hasStoragePermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        result.success(Environment.isExternalStorageManager())
                    } else {
                        result.success(true)
                    }
                }
                "requestStoragePermission" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        try {
                            val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION).apply {
                                data = Uri.parse("package:$packageName")
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            val intent = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                            startActivity(intent)
                            result.success(true)
                        }
                    } else {
                        result.success(true)
                    }
                }
                else -> result.notImplemented()
            }
        }

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, WIDGET_CHANNEL)
        widgetChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialAction" -> {
                    val action = pendingActionUri
                    pendingActionUri = null
                    result.success(action)
                }
                "updateWidgetData" -> {
                    val title = call.argument<String>("title") ?: ""
                    val snippet = call.argument<String>("snippet") ?: ""
                    val filePath = call.argument<String>("filePath")
                    val prefs = getSharedPreferences(QuickNoteAppWidget.PREFS_NAME, Context.MODE_PRIVATE)
                    val editor = prefs.edit()
                        .putString(QuickNoteAppWidget.KEY_RECENT_TITLE, title)
                        .putString(QuickNoteAppWidget.KEY_RECENT_SNIPPET, snippet)
                    if (filePath != null) {
                        editor.putString(QuickNoteAppWidget.KEY_RECENT_FILE_PATH, filePath)
                    }
                    editor.apply()
                    QuickNoteAppWidget.updateAllWidgets(applicationContext)
                    result.success(true)
                }
                "updateWidgetTheme" -> {
                    val bg = call.argument<Number>("bg")?.toInt()
                    val surface = call.argument<Number>("surface")?.toInt()
                    val fg = call.argument<Number>("fg")?.toInt()
                    val fgMuted = call.argument<Number>("fgMuted")?.toInt()
                    val accent = call.argument<Number>("accent")?.toInt()
                    val accentSecondary = call.argument<Number>("accentSecondary")?.toInt()
                    val onAccent = call.argument<Number>("onAccent")?.toInt()
                    if (bg != null && surface != null && fg != null && fgMuted != null &&
                        accent != null && accentSecondary != null && onAccent != null
                    ) {
                        val prefs = getSharedPreferences(QuickNoteAppWidget.PREFS_NAME, Context.MODE_PRIVATE)
                        prefs.edit()
                            .putBoolean(QuickNoteAppWidget.KEY_THEME_ENABLED, true)
                            .putInt(QuickNoteAppWidget.KEY_THEME_BG, bg)
                            .putInt(QuickNoteAppWidget.KEY_THEME_SURFACE, surface)
                            .putInt(QuickNoteAppWidget.KEY_THEME_FG, fg)
                            .putInt(QuickNoteAppWidget.KEY_THEME_FG_MUTED, fgMuted)
                            .putInt(QuickNoteAppWidget.KEY_THEME_ACCENT, accent)
                            .putInt(QuickNoteAppWidget.KEY_THEME_ACCENT_SECONDARY, accentSecondary)
                            .putInt(QuickNoteAppWidget.KEY_THEME_ON_ACCENT, onAccent)
                            .apply()
                        QuickNoteAppWidget.updateAllWidgets(applicationContext)
                    }
                    result.success(true)
                }
                "updateWorkspaceRoot" -> {
                    val root = call.argument<String>("root") ?: ""
                    if (root.isNotEmpty()) {
                        val prefs = getSharedPreferences(QuickNoteAppWidget.PREFS_NAME, Context.MODE_PRIVATE)
                        prefs.edit().putString(QuickNoteWriter.KEY_WORKSPACE_ROOT, root).apply()
                    }
                    result.success(true)
                }
                "showQuickNoteNotification" -> {
                    QuickNoteNotificationHelper.showQuickNoteNotification(applicationContext)
                    result.success(true)
                }
                "cancelQuickNoteNotification" -> {
                    QuickNoteNotificationHelper.cancelNotification(applicationContext)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        val devChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_CHANNEL)
        deviceChannel = devChannel
        devChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getDeviceMode" -> {
                    val map = mapOf(
                        "isDeX" to isDeXMode(),
                        "isMultiWindow" to isMultiWindow()
                    )
                    result.success(map)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SCANNER_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "scanDocument" -> {
                    try {
                        val options = GmsDocumentScannerOptions.Builder()
                            .setGalleryImportAllowed(true)
                            .setPageLimit(100)
                            .setResultFormats(RESULT_FORMAT_PDF, RESULT_FORMAT_JPEG)
                            .setScannerMode(SCANNER_MODE_FULL)
                            .build()

                        val scanner = GmsDocumentScanning.getClient(options)
                        scanner.getStartScanIntent(this)
                            .addOnSuccessListener { intentSender ->
                                scannerCallback = result
                                try {
                                    startIntentSenderForResult(intentSender, SCANNER_REQUEST_CODE, null, 0, 0, 0)
                                } catch (e: Exception) {
                                    scannerCallback = null
                                    result.error("SCANNER_START_FAILED", e.localizedMessage ?: e.message ?: e.toString(), null)
                                }
                            }
                            .addOnFailureListener { e ->
                                result.error("SCANNER_START_FAILED", e.localizedMessage ?: e.message ?: e.toString(), null)
                            }
                    } catch (e: Exception) {
                        result.error("SCANNER_EXCEPTION", e.localizedMessage ?: e.message ?: e.toString(), null)
                    }
                }
                "capturePhoto" -> {
                    try {
                        val photoDir = File(cacheDir, "camera_photos").apply { mkdirs() }
                        val photoFile = File(photoDir, "photo_${System.currentTimeMillis()}.jpg")
                        val photoUri = FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            photoFile,
                        )
                        val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                            putExtra(MediaStore.EXTRA_OUTPUT, photoUri)
                            addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        if (intent.resolveActivity(packageManager) != null) {
                            cameraPhotoCallback = result
                            pendingCameraPhotoFile = photoFile
                            startActivityForResult(intent, CAMERA_PHOTO_REQUEST_CODE)
                        } else {
                            result.error("NO_CAMERA_APP", "No camera app found on this device", null)
                        }
                    } catch (e: Exception) {
                        cameraPhotoCallback = null
                        pendingCameraPhotoFile = null
                        result.error("CAMERA_EXCEPTION", e.localizedMessage ?: e.message ?: e.toString(), null)
                    }
                }
                "isScannerAvailable" -> {
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SHARE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "shareFile" -> {
                    val filePath = call.argument<String>("filePath")
                    val mimeType = call.argument<String>("mimeType") ?: "*/*"
                    val subject = call.argument<String>("subject")
                    if (filePath.isNullOrEmpty()) {
                        result.error("INVALID_ARGS", "filePath is required", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val sourceFile = File(filePath)
                        if (!sourceFile.exists() || !sourceFile.isFile) {
                            result.error("FILE_NOT_FOUND", "File does not exist: $filePath", null)
                            return@setMethodCallHandler
                        }
                        val shareDir = File(cacheDir, "shared_files").apply { mkdirs() }
                        val cutoff = System.currentTimeMillis() - 24L * 60L * 60L * 1000L
                        shareDir.listFiles()?.forEach { existing ->
                            if (existing.lastModified() < cutoff) {
                                try { existing.delete() } catch (_: Exception) {}
                            }
                        }
                        val stagedFile = File(shareDir, sourceFile.name)
                        sourceFile.copyTo(stagedFile, overwrite = true)

                        val contentUri = FileProvider.getUriForFile(
                            this,
                            "$packageName.fileprovider",
                            stagedFile,
                        )
                        val sendIntent = Intent(Intent.ACTION_SEND).apply {
                            type = mimeType
                            putExtra(Intent.EXTRA_STREAM, contentUri)
                            putExtra(Intent.EXTRA_SUBJECT, subject ?: sourceFile.name)
                            clipData = ClipData.newRawUri(sourceFile.name, contentUri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        val chooser = Intent.createChooser(sendIntent, "Share ${sourceFile.name}").apply {
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivity(chooser)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SHARE_FAILED", e.localizedMessage ?: e.message ?: e.toString(), null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        liteRtLmBridge?.dispose()
        liteRtLmBridge = LiteRtLmBridge(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun onDestroy() {
        liteRtLmBridge?.dispose()
        liteRtLmBridge = null
        super.onDestroy()
    }
}
