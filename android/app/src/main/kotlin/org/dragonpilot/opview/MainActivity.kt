package org.dragonpilot.opview

import android.content.Context
import android.content.Intent
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity: FlutterActivity() {
    private val WAKE_LOCK_CHANNEL = "org.dragonpilot.opview/wake_lock"
    private val STEREO_CHIMES_CHANNEL = "org.dragonpilot.opview/stereo_chimes"
    private val AMBIENT_LIGHT_CHANNEL = "org.dragonpilot.opview/ambient_light"
    private val NAV_SHARE_CHANNEL = "org.dragonpilot.opview/nav_share"
    private var navShareChannel: MethodChannel? = null
    private var pendingSharedNav: String? = null
    private var ambientLightListener: SensorEventListener? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private var activeTrack: AudioTrack? = null
    private var activeFocusRequest: AudioFocusRequest? = null
    private var releaseRunnable: Runnable? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        captureSharedNavIntent(intent)
        // Ensure the app-specific external files dir exists so Dart can mirror
        // flagged moments there for `adb pull` (no storage permission needed).
        try {
            getExternalFilesDir(null)
        } catch (_: Exception) {
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val shared = extractSharedNavText(intent)
        if (shared != null) {
            val ch = navShareChannel
            if (ch != null) {
                ch.invokeMethod("onSharedNav", shared)
            } else {
                pendingSharedNav = shared
            }
        }
    }

    private fun captureSharedNavIntent(intent: Intent?) {
        val shared = extractSharedNavText(intent)
        if (shared != null) {
            pendingSharedNav = shared
        }
    }

    private fun extractSharedNavText(intent: Intent?): String? {
        if (intent == null) return null
        return when (intent.action) {
            Intent.ACTION_SEND -> {
                val text = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim()
                if (!text.isNullOrEmpty()) text else null
            }
            Intent.ACTION_VIEW -> {
                val data = intent.dataString?.trim()
                if (!data.isNullOrEmpty()) data else null
            }
            else -> null
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, WAKE_LOCK_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "setKeepScreenOn") {
                val enabled = call.arguments as? Boolean ?: true
                if (enabled) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
                result.success(null)
            } else {
                result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, STEREO_CHIMES_CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "playWav") {
                val args = call.arguments as? Map<*, *>
                val wav = args?.get("wav") as? ByteArray
                val durationMs = (args?.get("durationMs") as? Number)?.toLong() ?: 200L
                if (wav != null && wav.size > 44) {
                    playStereoPcmWav(wav, durationMs)
                }
                result.success(null)
            } else {
                result.notImplemented()
            }
        }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, AMBIENT_LIGHT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    stopAmbientLightSensor()
                    val sensorManager = getSystemService(Context.SENSOR_SERVICE) as? SensorManager
                    val lightSensor = sensorManager?.getDefaultSensor(Sensor.TYPE_LIGHT)
                    if (sensorManager == null || lightSensor == null || events == null) {
                        return
                    }
                    val listener = object : SensorEventListener {
                        override fun onSensorChanged(event: SensorEvent?) {
                            val lux = event?.values?.firstOrNull()?.toDouble() ?: return
                            events.success(lux)
                        }
                        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
                    }
                    ambientLightListener = listener
                    sensorManager.registerListener(listener, lightSensor, SensorManager.SENSOR_DELAY_NORMAL)
                }

                override fun onCancel(arguments: Any?) {
                    stopAmbientLightSensor()
                }
            })

        val shareCh = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NAV_SHARE_CHANNEL)
        navShareChannel = shareCh
        shareCh.setMethodCallHandler { call, result ->
            if (call.method == "getInitialSharedNav") {
                val initial = pendingSharedNav
                pendingSharedNav = null
                result.success(initial)
            } else {
                result.notImplemented()
            }
        }
    }

    private fun stopAmbientLightSensor() {
        val listener = ambientLightListener ?: return
        ambientLightListener = null
        try {
            val sensorManager = getSystemService(Context.SENSOR_SERVICE) as? SensorManager
            sensorManager?.unregisterListener(listener)
        } catch (_: Exception) {
        }
    }

    private fun playStereoPcmWav(wav: ByteArray, durationMs: Long) {
        try {
            stopActiveChime()
            val pcmLen = wav.size - 44
            val pcm = wav.copyOfRange(44, wav.size)

            val audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()

            if (audioManager != null) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
                        .setAudioAttributes(attrs)
                        .setOnAudioFocusChangeListener {}
                        .build()
                    audioManager.requestAudioFocus(req)
                    activeFocusRequest = req
                } else {
                    @Suppress("DEPRECATION")
                    audioManager.requestAudioFocus(
                        null,
                        AudioManager.STREAM_MUSIC,
                        AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK
                    )
                }
            }

            val format = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(44100)
                .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                .build()

            val track = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                AudioTrack.Builder()
                    .setAudioAttributes(attrs)
                    .setAudioFormat(format)
                    .setTransferMode(AudioTrack.MODE_STATIC)
                    .setBufferSizeInBytes(pcmLen)
                    .build()
            } else {
                AudioTrack(
                    attrs,
                    format,
                    pcmLen,
                    AudioTrack.MODE_STATIC,
                    AudioManager.AUDIO_SESSION_ID_GENERATE
                )
            }

            track.write(pcm, 0, pcmLen)
            track.play()
            activeTrack = track

            val cleanup = Runnable { stopActiveChime() }
            releaseRunnable = cleanup
            mainHandler.postDelayed(cleanup, durationMs + 80L)
        } catch (_: Exception) {
            stopActiveChime()
        }
    }

    private fun stopActiveChime() {
        releaseRunnable?.let { mainHandler.removeCallbacks(it) }
        releaseRunnable = null
        try {
            activeTrack?.let { t ->
                if (t.playState == AudioTrack.PLAYSTATE_PLAYING) {
                    t.stop()
                }
                t.release()
            }
        } catch (_: Exception) {
        }
        activeTrack = null

        try {
            val audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            if (audioManager != null) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    activeFocusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
                } else {
                    @Suppress("DEPRECATION")
                    audioManager.abandonAudioFocus(null)
                }
            }
        } catch (_: Exception) {
        }
        activeFocusRequest = null
    }

    override fun onDestroy() {
        stopAmbientLightSensor()
        stopActiveChime()
        super.onDestroy()
    }
}
