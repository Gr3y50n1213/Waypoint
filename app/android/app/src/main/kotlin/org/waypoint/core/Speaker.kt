package org.waypoint.core

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import android.util.Log
import java.util.Locale

/**
 * The one voice a recording speaks with (polish pass 1.8): voice cues and the interval coach both
 * go through here, in one queue, so they never talk over each other. Music is lowered while it
 * speaks and comes back after; nothing is said during a phone call. It picks the best voice on
 * the phone that works offline, for the phone's English, else US English. Uses the phone's own
 * text-to-speech engine; nothing is sent anywhere.
 */
class Speaker(context: Context, rate: Float = 1f) {
    companion object {
        private const val TAG = "WaypointVoice"

        /** Speech rates for Slower, Normal and Faster. */
        val RATES = floatArrayOf(0.85f, 1f, 1.15f)

        /** The language spoken: the phone's own when it is English, else US English. */
        fun language(): Locale {
            val d = Locale.getDefault()
            return if (d.language == "en") d else Locale.US
        }

        /**
         * The best installed voice for [want] that needs no signal: the phone's own country first,
         * then the highest quality, then the quickest to start.
         */
        fun best(voices: Collection<Voice>?, want: Locale): Voice? = voices.orEmpty()
            .filter {
                it.locale.language == want.language &&
                    !it.isNetworkConnectionRequired &&
                    !it.features.orEmpty().contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED)
            }
            .sortedWith(
                compareBy<Voice>({ if (it.locale.country == want.country) 0 else 1 })
                    .thenByDescending { it.quality }
                    .thenBy { it.latency },
            )
            .firstOrNull()

        /** "English (US), high quality", for Settings, Voice cues. */
        fun describe(v: Voice?, want: Locale): String {
            val name = (v?.locale ?: want).let { l ->
                val country = if (l.country.isEmpty()) "" else " (${l.country})"
                "${l.getDisplayLanguage(Locale.US)}$country"
            }
            val q = when {
                v == null -> "standard"
                v.quality >= Voice.QUALITY_HIGH -> "high quality"
                v.quality >= Voice.QUALITY_NORMAL -> "normal quality"
                else -> "basic quality"
            }
            return "$name, $q"
        }
    }

    private val app = context.applicationContext
    private val audio = app.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val main = Handler(Looper.getMainLooper())
    private val attrs = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .build()
    private val focus: AudioFocusRequest? = if (Build.VERSION.SDK_INT >= 26) {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
            .setAudioAttributes(attrs)
            .build()
    } else {
        null
    }

    @Volatile private var ready = false
    private var failed = false
    private var queued = 0
    private var focused = false
    private var count = 0
    private val early = mutableListOf<String>()
    private var closing = false

    /** The voice in use, once ready. */
    var voice: Voice? = null
        private set

    private val tts: TextToSpeech = TextToSpeech(app) { status -> main.post { started(status, rate) } }

    private fun started(status: Int, rate: Float) {
        if (status != TextToSpeech.SUCCESS) {
            failed = true
            Log.e(TAG, "text-to-speech could not start (status $status); nothing is spoken")
            return
        }
        val want = language()
        val v = try {
            best(tts.voices, want)
        } catch (e: Exception) {
            null
        }
        if (v != null) {
            tts.setVoice(v)
        } else {
            val r = tts.setLanguage(want)
            if (r == TextToSpeech.LANG_MISSING_DATA || r == TextToSpeech.LANG_NOT_SUPPORTED) {
                failed = true
                Log.e(TAG, "no English voice on this phone; nothing is spoken")
                return
            }
        }
        voice = tts.voice
        tts.setSpeechRate(rate)
        tts.setAudioAttributes(attrs)
        tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(id: String?) {}
            override fun onDone(id: String?) {
                main.post { finished() }
            }

            @Deprecated("Required on older Android versions")
            override fun onError(id: String?) {
                main.post { finished() }
            }

            override fun onError(id: String?, code: Int) {
                main.post { finished() }
            }
        })
        ready = true
        val waiting = early.toList()
        early.clear()
        waiting.forEach { say(it) }
    }

    /** On a call (or one ringing): no cues, they would talk over the person. */
    private fun inCall(): Boolean = when (audio.mode) {
        AudioManager.MODE_IN_CALL, AudioManager.MODE_IN_COMMUNICATION, AudioManager.MODE_RINGTONE -> true
        else -> false
    }

    /** Says [text] after anything already queued. */
    fun say(text: String) {
        if (text.isBlank() || failed || closing) return
        // Never the words: they can hold names the person typed (an exercise, a plan's block).
        Log.i(TAG, "say: ${text.length} characters (voice ready: $ready)")
        if (!ready) {
            if (early.size < 4) early += text
            return
        }
        if (inCall()) return
        if (!focused) {
            focused = if (focus != null && Build.VERSION.SDK_INT >= 26) {
                audio.requestAudioFocus(focus) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            } else {
                @Suppress("DEPRECATION")
                audio.requestAudioFocus(null, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK) ==
                    AudioManager.AUDIOFOCUS_REQUEST_GRANTED
            }
        }
        queued++
        tts.speak(text, TextToSpeech.QUEUE_ADD, Bundle(), "wp${count++}")
    }

    private fun finished() {
        queued = (queued - 1).coerceAtLeast(0)
        if (queued > 0) return
        release()
        if (closing) close()
    }

    private fun release() {
        if (!focused) return
        focused = false
        if (focus != null && Build.VERSION.SDK_INT >= 26) {
            audio.abandonAudioFocusRequest(focus)
        } else {
            @Suppress("DEPRECATION")
            audio.abandonAudioFocus(null)
        }
    }

    /** Stops at once (a new recording, or the service ending without a last word). */
    fun shutdown() {
        closing = true
        close()
    }

    /** Lets what is queued finish (a last "Recording finished"), then stops; at most 10 s. */
    fun shutdownAfterSpeaking() {
        if (queued == 0) {
            shutdown()
            return
        }
        closing = true
        main.postDelayed({ close() }, 10_000)
    }

    private var closed = false

    private fun close() {
        if (closed) return
        closed = true
        release()
        try {
            tts.stop()
            tts.shutdown()
        } catch (e: Exception) {
            Log.w(TAG, "shutdown: ${e.message}")
        }
    }
}
