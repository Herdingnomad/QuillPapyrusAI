package com.jessiejensen.quill_papyrus_ai

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import com.google.ai.edge.litertlm.Backend
import com.google.ai.edge.litertlm.Content
import com.google.ai.edge.litertlm.Contents
import com.google.ai.edge.litertlm.Conversation
import com.google.ai.edge.litertlm.ConversationConfig
import com.google.ai.edge.litertlm.Engine
import com.google.ai.edge.litertlm.EngineConfig
import com.google.ai.edge.litertlm.Message
import com.google.ai.edge.litertlm.SamplerConfig
import com.google.ai.edge.litertlm.ThinkingConfig
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Native Android LiteRT-LM bridge supporting explicit maxNumTokens (4K/8K/16K KV cache),
 * visionBackend, and audioBackend directly on Google's litertlm-android SDK.
 */
class LiteRtLmBridge(
    private val context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        const val METHOD_CHANNEL = "com.jessiejensen.quill_papyrus_ai/litert_lm"
        const val EVENT_CHANNEL = "com.jessiejensen.quill_papyrus_ai/litert_lm_stream"
    }

    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL)
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val engines = ConcurrentHashMap<String, Engine>()
    private val engineHasVision = ConcurrentHashMap<String, Boolean>()
    private val engineHasAudio = ConcurrentHashMap<String, Boolean>()
    private val conversations = ConcurrentHashMap<String, Conversation>()
    private val conversationEngineMap = ConcurrentHashMap<String, String>()
    private val activeStreamJobs = ConcurrentHashMap<String, Job>()
    // Serializes all native LiteRT-LM JNI operations so conversation.close() or
    // concurrent inference calls can never free C++ state under an active worker thread.
    private val inferenceMutex = Mutex()
    private var eventSink: EventChannel.EventSink? = null

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "createEngine" -> handleCreateEngine(call, result)
            "disposeEngine" -> handleDisposeEngine(call, result)
            "createConversation" -> handleCreateConversation(call, result)
            "disposeConversation" -> handleDisposeConversation(call, result)
            "sendMessage" -> handleSendMessage(call, result)
            "startMessageStream" -> handleStartMessageStream(call, result)
            "cancelMessageStream" -> handleCancelMessageStream(call, result)
            else -> result.notImplemented()
        }
    }

    private fun handleCancelMessageStream(call: MethodCall, result: MethodChannel.Result) {
        val convId = call.argument<String>("conversationId")
        if (convId != null) {
            activeStreamJobs.remove(convId)?.cancel()
        }
        result.success(null)
    }

    private fun handleCreateEngine(call: MethodCall, result: MethodChannel.Result) {
        scope.launch {
            try {
                val modelPath = call.argument<String>("modelPath")!!
                val backendName = call.argument<String>("backend") ?: "gpu"
                val visionBackendName = call.argument<String>("visionBackend")
                val audioBackendName = call.argument<String>("audioBackend")
                val maxNumTokens = call.argument<Number>("maxNumTokens")?.toInt()
                val cacheDir = call.argument<String>("cacheDir")

                val defaultCacheDir = File(context.cacheDir, "litert_cache").apply { mkdirs() }.absolutePath
                val engineConfig = EngineConfig(
                    modelPath = modelPath,
                    backend = parseBackend(backendName),
                    visionBackend = visionBackendName?.let { parseBackend(it) },
                    audioBackend = audioBackendName?.let { parseBackend(it) },
                    maxNumTokens = maxNumTokens,
                    cacheDir = cacheDir ?: defaultCacheDir,
                )

                val engine = Engine(engineConfig)
                engine.initialize()

                val engineId = UUID.randomUUID().toString()
                engines[engineId] = engine
                engineHasVision[engineId] = !visionBackendName.isNullOrBlank()
                engineHasAudio[engineId] = !audioBackendName.isNullOrBlank()

                withContext(Dispatchers.Main) {
                    result.success(engineId)
                }
            } catch (e: Exception) {
                withContext(Dispatchers.Main) {
                    result.error("ENGINE_ERROR", e.message ?: e.toString(), e.stackTraceToString())
                }
            }
        }
    }

    private fun handleDisposeEngine(call: MethodCall, result: MethodChannel.Result) {
        val engineId = call.argument<String>("engineId") ?: ""
        scope.launch {
            val convIds = conversationEngineMap.entries
                .filter { it.value == engineId }
                .map { it.key }
            for (convId in convIds) {
                activeStreamJobs.remove(convId)?.cancel()
            }
            inferenceMutex.withLock {
                for (convId in convIds) {
                    try {
                        conversations.remove(convId)?.close()
                    } catch (_: Exception) {}
                    conversationEngineMap.remove(convId)
                }
                try {
                    engines.remove(engineId)?.close()
                } catch (_: Exception) {}
                engineHasVision.remove(engineId)
                engineHasAudio.remove(engineId)
            }
            withContext(Dispatchers.Main) {
                result.success(null)
            }
        }
    }

    private fun handleCreateConversation(call: MethodCall, result: MethodChannel.Result) {
        scope.launch {
            try {
                val engineId = call.argument<String>("engineId")!!
                @Suppress("UNCHECKED_CAST")
                val configMap = call.argument<Map<String, Any>>("config")

                val convId = inferenceMutex.withLock {
                    val engine = engines[engineId]
                        ?: throw IllegalStateException("Engine not found: $engineId")
                    val conversation = if (configMap != null) {
                        engine.createConversation(parseConversationConfig(configMap))
                    } else {
                        engine.createConversation()
                    }
                    val id = UUID.randomUUID().toString()
                    conversations[id] = conversation
                    conversationEngineMap[id] = engineId
                    id
                }

                withContext(Dispatchers.Main) {
                    result.success(convId)
                }
            } catch (e: Exception) {
                withContext(Dispatchers.Main) {
                    result.error("CONVERSATION_ERROR", e.message ?: e.toString(), e.stackTraceToString())
                }
            }
        }
    }

    private fun handleDisposeConversation(call: MethodCall, result: MethodChannel.Result) {
        val convId = call.argument<String>("conversationId") ?: ""
        scope.launch {
            // Cancel any in-flight stream first, then wait for inferenceMutex before
            // closing the native Conversation so liblitertlm_jni.so never hits a null pointer.
            activeStreamJobs.remove(convId)?.cancel()
            inferenceMutex.withLock {
                try {
                    conversations.remove(convId)?.close()
                } catch (_: Exception) {}
                conversationEngineMap.remove(convId)
            }
            withContext(Dispatchers.Main) {
                result.success(null)
            }
        }
    }

    private fun handleSendMessage(call: MethodCall, result: MethodChannel.Result) {
        scope.launch {
            try {
                val convId = call.argument<String>("conversationId")!!
                @Suppress("UNCHECKED_CAST")
                val contentsList = call.argument<List<Map<String, Any>>>("contents")!!
                val enableThinking = call.argument<Boolean>("enableThinking") ?: false
                val engineId = conversationEngineMap[convId]
                validateModalitiesForEngine(engineId, contentsList)
                val contents = parseContents(contentsList)

                val text = inferenceMutex.withLock {
                    val conversation = conversations[convId]
                        ?: throw IllegalStateException("Conversation not found: $convId")
                    val response = conversation.sendMessage(
                        contents,
                        thinkingConfig = ThinkingConfig(enableThinking = enableThinking),
                    )
                    extractText(response)
                }

                withContext(Dispatchers.Main) {
                    result.success(mapOf("text" to text))
                }
            } catch (e: Exception) {
                withContext(Dispatchers.Main) {
                    result.error("MESSAGE_ERROR", e.message ?: e.toString(), e.stackTraceToString())
                }
            }
        }
    }

    private fun handleStartMessageStream(call: MethodCall, result: MethodChannel.Result) {
        val convId = call.argument<String>("conversationId")
        @Suppress("UNCHECKED_CAST")
        val contentsList = call.argument<List<Map<String, Any>>>("contents")
        val enableThinking = call.argument<Boolean>("enableThinking") ?: false
        if (convId == null || contentsList == null) {
            result.error("STREAM_ERROR", "Missing conversationId or contents", null)
            return
        }

        val job = scope.launch {
            var methodResultSent = false
            try {
                val engineId = conversationEngineMap[convId]
                validateModalitiesForEngine(engineId, contentsList)
                val contents = parseContents(contentsList)
                inferenceMutex.withLock {
                    val conversation = conversations[convId]
                        ?: throw IllegalStateException("Conversation not found: $convId")

                    val flow = conversation.sendMessageAsync(
                        contents,
                        thinkingConfig = ThinkingConfig(enableThinking = enableThinking),
                    )

                    withContext(Dispatchers.Main) {
                        methodResultSent = true
                        result.success(null)
                    }

                    flow.collect { message: Message ->
                        val text = extractText(message)
                        withContext(Dispatchers.Main) {
                            eventSink?.success(
                                mapOf(
                                    "conversationId" to convId,
                                    "text" to text,
                                    "done" to false,
                                )
                            )
                        }
                    }

                    withContext(Dispatchers.Main) {
                        eventSink?.success(
                            mapOf(
                                "conversationId" to convId,
                                "text" to "",
                                "done" to true,
                            )
                        )
                    }
                }
            } catch (e: CancellationException) {
                if (!methodResultSent) {
                    withContext(Dispatchers.Main) {
                        result.success(null)
                    }
                }
                withContext(Dispatchers.Main) {
                    eventSink?.success(
                        mapOf(
                            "conversationId" to convId,
                            "text" to "",
                            "done" to true,
                        )
                    )
                }
                throw e
            } catch (e: Exception) {
                withContext(Dispatchers.Main) {
                    if (!methodResultSent) {
                        result.error("STREAM_ERROR", e.message ?: e.toString(), null)
                    } else {
                        eventSink?.error("STREAM_ERROR", e.message ?: e.toString(), null)
                    }
                }
            } finally {
                activeStreamJobs.remove(convId)
            }
        }
        activeStreamJobs[convId] = job
    }

    private fun parseBackend(name: String): Backend = when (name.lowercase()) {
        "gpu" -> Backend.GPU()
        "npu" -> Backend.NPU(context.applicationInfo.nativeLibraryDir)
        else -> Backend.CPU()
    }

    @Suppress("UNCHECKED_CAST")
    private fun parseConversationConfig(map: Map<String, Any>): ConversationConfig {
        val systemInstruction = map["systemInstruction"] as? String
        val samplerMap = map["samplerConfig"] as? Map<String, Any>
        val initialMsgsList = map["initialMessages"] as? List<Map<String, Any>>

        var config = ConversationConfig()
        if (!systemInstruction.isNullOrEmpty()) {
            config = config.copy(systemInstruction = Contents.of(systemInstruction))
        }
        if (!initialMsgsList.isNullOrEmpty()) {
            val msgs = initialMsgsList.map { msgMap ->
                val role = msgMap["role"] as? String ?: "user"
                val text = msgMap["text"] as? String ?: ""
                if (role == "model") Message.model(text) else Message.user(text)
            }
            config = config.copy(initialMessages = msgs)
        }
        if (samplerMap != null) {
            config = config.copy(
                samplerConfig = SamplerConfig(
                    topK = (samplerMap["topK"] as? Number)?.toInt() ?: 64,
                    topP = (samplerMap["topP"] as? Number)?.toDouble() ?: 0.95,
                    temperature = (samplerMap["temperature"] as? Number)?.toDouble() ?: 0.55,
                )
            )
        }
        return config
    }

    private fun validateModalitiesForEngine(engineId: String?, contentsList: List<Map<String, Any>>) {
        val hasImage = contentsList.any { it["type"] == "imageFile" }
        val hasAudio = contentsList.any { it["type"] == "audioFile" }
        if (hasImage && engineHasVision[engineId] != true) {
            throw IllegalStateException(
                "Vision is not enabled on the currently loaded model (it initialized in text-only mode). Load a multimodal .litertlm model (e.g. Gemma 4 E2B/E4B) to analyze images."
            )
        }
        if (hasAudio && engineHasAudio[engineId] != true) {
            throw IllegalStateException(
                "Audio input is not enabled on the currently loaded model."
            )
        }
    }

    /**
     * Downscales oversized screenshots and normalizes to a clean RGB JPEG in cacheDir
     * so native LiteRT-LM vision encoders never crash on huge or alpha-channel screenshots.
     */
    private fun prepareImageForLiteRt(rawPath: String): String {
        val srcFile = File(rawPath)
        if (!srcFile.exists() || srcFile.length() == 0L) {
            throw IllegalArgumentException("Image file not found or empty: $rawPath")
        }

        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(rawPath, bounds)
        val origW = bounds.outWidth
        val origH = bounds.outHeight
        if (origW <= 0 || origH <= 0) {
            throw IllegalArgumentException("Could not decode image: $rawPath")
        }

        val maxDim = 896
        var sampleSize = 1
        while ((origW / sampleSize) > maxDim * 2 || (origH / sampleSize) > maxDim * 2) {
            sampleSize *= 2
        }

        val decodeOpts = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val decoded = BitmapFactory.decodeFile(rawPath, decodeOpts)
            ?: throw IllegalArgumentException("Failed to decode bitmap: $rawPath")

        val finalBitmap = if (decoded.width > maxDim || decoded.height > maxDim) {
            val scale = maxDim.toFloat() / maxOf(decoded.width, decoded.height).toFloat()
            val targetW = (decoded.width * scale).toInt().coerceAtLeast(1)
            val targetH = (decoded.height * scale).toInt().coerceAtLeast(1)
            val scaled = Bitmap.createScaledBitmap(decoded, targetW, targetH, true)
            if (scaled !== decoded) decoded.recycle()
            scaled
        } else {
            decoded
        }

        val outFile = File(context.cacheDir, "litert_img_${System.currentTimeMillis()}.jpg")
        FileOutputStream(outFile).use { fos ->
            finalBitmap.compress(Bitmap.CompressFormat.JPEG, 88, fos)
        }
        finalBitmap.recycle()
        return outFile.absolutePath
    }

    /**
     * Validates an audio file and ensures it is in 16kHz mono 16-bit PCM WAV format
     * required by LiteRT-LM's native Gemma 4 audio encoder. Legacy `.m4a`/`.aac`/`.mp3`
     * voice memos are decoded on-device via Android MediaExtractor + MediaCodec.
     */
    private fun prepareAudioForLiteRt(rawPath: String): String {
        val srcFile = File(rawPath)
        if (!srcFile.exists() || srcFile.length() == 0L) {
            throw IllegalArgumentException("Audio file not found or empty: $rawPath")
        }
        if (rawPath.lowercase().endsWith(".wav")) {
            return rawPath
        }

        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(rawPath)
            var audioTrackIndex = -1
            var inputFormat: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val fmt = extractor.getTrackFormat(i)
                val mime = fmt.getString(MediaFormat.KEY_MIME) ?: ""
                if (mime.startsWith("audio/")) {
                    audioTrackIndex = i
                    inputFormat = fmt
                    break
                }
            }
            if (audioTrackIndex < 0 || inputFormat == null) {
                throw IllegalArgumentException("No audio track found in file: $rawPath")
            }

            extractor.selectTrack(audioTrackIndex)
            val mime = inputFormat.getString(MediaFormat.KEY_MIME)!!
            var sampleRate = inputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channelCount = inputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)

            codec = MediaCodec.createDecoderByType(mime)
            codec.configure(inputFormat, null, null, 0)
            codec.start()

            val pcmOut = ByteArrayOutputStream()
            val bufferInfo = MediaCodec.BufferInfo()
            var sawInputEOS = false
            var sawOutputEOS = false

            while (!sawOutputEOS) {
                if (!sawInputEOS) {
                    val inIdx = codec.dequeueInputBuffer(10_000)
                    if (inIdx >= 0) {
                        val inBuf = codec.getInputBuffer(inIdx)!!
                        val sampleSize = extractor.readSampleData(inBuf, 0)
                        if (sampleSize < 0) {
                            codec.queueInputBuffer(inIdx, 0, 0, 0L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            sawInputEOS = true
                        } else {
                            codec.queueInputBuffer(inIdx, 0, sampleSize, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }

                val outIdx = codec.dequeueOutputBuffer(bufferInfo, 10_000)
                when {
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val outFmt = codec.outputFormat
                        if (outFmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            sampleRate = outFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        }
                        if (outFmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            channelCount = outFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        }
                    }
                    outIdx >= 0 -> {
                        val outBuf = codec.getOutputBuffer(outIdx)
                        if (outBuf != null && bufferInfo.size > 0) {
                            outBuf.position(bufferInfo.offset)
                            outBuf.limit(bufferInfo.offset + bufferInfo.size)
                            val chunk = ByteArray(bufferInfo.size)
                            outBuf.get(chunk)
                            pcmOut.write(chunk)
                        }
                        codec.releaseOutputBuffer(outIdx, false)
                        if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            sawOutputEOS = true
                        }
                    }
                }
            }

            val rawPcm = pcmOut.toByteArray()
            if (rawPcm.isEmpty()) {
                throw IllegalArgumentException("Decoded audio stream was empty: $rawPath")
            }

            // Convert 16-bit little-endian interleaved PCM to mono
            val totalShorts = rawPcm.size / 2
            val shortBuf = ByteBuffer.wrap(rawPcm).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
            val frameCount = totalShorts / channelCount.coerceAtLeast(1)
            val mono = ShortArray(frameCount)
            if (channelCount <= 1) {
                shortBuf.get(mono)
            } else {
                for (i in 0 until frameCount) {
                    var sum = 0
                    for (c in 0 until channelCount) {
                        sum += shortBuf.get(i * channelCount + c).toInt()
                    }
                    mono[i] = (sum / channelCount).toShort()
                }
            }

            // Resample linearly to 16000 Hz if needed
            val targetRate = 16000
            val finalMono = if (sampleRate == targetRate || sampleRate <= 0) {
                mono
            } else {
                val outLen = ((mono.size.toLong() * targetRate) / sampleRate).toInt().coerceAtLeast(1)
                val resampled = ShortArray(outLen)
                val ratio = sampleRate.toDouble() / targetRate.toDouble()
                for (i in 0 until outLen) {
                    val srcPos = i * ratio
                    val idx0 = srcPos.toInt().coerceIn(0, mono.size - 1)
                    val idx1 = (idx0 + 1).coerceIn(0, mono.size - 1)
                    val frac = srcPos - idx0
                    resampled[i] = (mono[idx0] * (1.0 - frac) + mono[idx1] * frac).toInt().toShort()
                }
                resampled
            }

            val outFile = File(context.cacheDir, "litert_audio_${System.currentTimeMillis()}.wav")
            writePcm16Wav(outFile, finalMono, targetRate)
            return outFile.absolutePath
        } finally {
            try { codec?.stop() } catch (_: Exception) {}
            try { codec?.release() } catch (_: Exception) {}
            try { extractor.release() } catch (_: Exception) {}
        }
    }

    private fun writePcm16Wav(file: File, samples: ShortArray, sampleRate: Int) {
        val dataSize = samples.size * 2
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray(Charsets.US_ASCII))
            putInt(36 + dataSize)
            put("WAVE".toByteArray(Charsets.US_ASCII))
            put("fmt ".toByteArray(Charsets.US_ASCII))
            putInt(16) // PCM chunk size
            putShort(1) // PCM format
            putShort(1) // mono
            putInt(sampleRate)
            putInt(sampleRate * 2) // byte rate
            putShort(2) // block align
            putShort(16) // bits per sample
            put("data".toByteArray(Charsets.US_ASCII))
            putInt(dataSize)
        }
        val pcmBytes = ByteBuffer.allocate(dataSize).order(ByteOrder.LITTLE_ENDIAN)
        for (s in samples) {
            pcmBytes.putShort(s)
        }
        FileOutputStream(file).use { fos ->
            fos.write(header.array())
            fos.write(pcmBytes.array())
        }
    }

    private fun parseContents(contentsList: List<Map<String, Any>>): Contents {
        val parts = mutableListOf<Content>()
        for (content in contentsList) {
            when (content["type"]) {
                "text" -> parts.add(Content.Text(content["text"] as String))
                "imageFile" -> {
                    val safePath = prepareImageForLiteRt(content["path"] as String)
                    parts.add(Content.ImageFile(safePath))
                }
                "audioFile" -> {
                    val safeAudioPath = prepareAudioForLiteRt(content["path"] as String)
                    parts.add(Content.AudioFile(safeAudioPath))
                }
            }
        }
        return Contents.of(parts)
    }

    private fun extractText(message: Message): String {
        return message.contents.contents
            .filterIsInstance<Content.Text>()
            .joinToString("") { it.text }
    }

    fun dispose() {
        conversations.values.forEach { try { it.close() } catch (_: Exception) {} }
        conversations.clear()
        engines.values.forEach { try { it.close() } catch (_: Exception) {} }
        engines.clear()
        scope.cancel()
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
    }
}
