package com.cinevault.cinevault

import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaLibraryInfo
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.TransferListener
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.audio.ForwardingAudioSink
import androidx.media3.exoplayer.audio.TeeAudioProcessor
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.log10
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * RADIO EN DIRECT — moteur NATIF (media3 ExoPlayer), à la place de video_player pour la
 * radio (contrat R4, design/CONTRATS_V3.md). Les films ne passent pas par ici.
 *
 *  - Canal `cinevault/radio` : play {url, session, hls, headers, volume}, pause, resume,
 *    stop, setVolume {volume}, visualizer {on}, release.
 *  - Canal d'événements `cinevault/radio_events` (fil principal) :
 *      {t:"state", s, state:"buffering"|"ready"|"ended"|"idle", playing, why}
 *         why (son coupé alors que le flux est prêt) : "transient" (appel, notification —
 *         ExoPlayer reprend seul), "focus" (une autre appli a pris le son), "noisy" (casque
 *         débranché), "user", "other" ;
 *      {t:"error", s, code, http, message} ;
 *      {t:"bands", s, v:[32 doubles 0..1]} — le VRAI spectre de ce qui sort du haut-parleur,
 *         ~30 fois/s, seulement pendant la lecture et quand Flutter en veut (visualizer).
 *  - StreamTheWorld (la plupart des radios du Québec) : « Range: bytes=0- » à CES hôtes
 *    seulement (voir [StwRangeDataSource]) + agent HTTP honnête (un agent « navigateur »
 *    sans Range = coupure après 32 Ko, vérifié).
 *  - Focus audio (pause pendant un appel, reprise après), casque débranché = pause, verrou
 *    réseau pendant la lecture (écran éteint). UN seul lecteur, réutilisé d'une radio à
 *    l'autre (zapper ne bloque jamais l'interface), libéré après 5 min d'arrêt.
 */
@OptIn(UnstableApi::class)
object RadioEngine {
    private const val METHODS = "cinevault/radio"
    private const val EVENTS = "cinevault/radio_events"
    private const val FRAME_MS = 33L                  // ~30 images de bandes par seconde
    private const val IDLE_RELEASE_MS = 5 * 60_000L

    private val main = Handler(Looper.getMainLooper())
    private var appContext: Context? = null
    private var messenger: BinaryMessenger? = null
    private var events: EventChannel.EventSink? = null
    private var player: ExoPlayer? = null
    private val spectrum = RadioSpectrum()

    /** Session choisie par Dart à chaque play : les événements la portent (Dart ignore les vieux). */
    private var session = 0
    private var volume = 1f
    private var wantBands = false
    private var bandsRunning = false
    private var lastState = ""
    private var pwrReason = Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST

    fun register(context: Context, messenger: BinaryMessenger) {
        appContext = context.applicationContext
        val old = this.messenger
        if (old != null && old !== messenger) {
            // Nouveau moteur Flutter : l'ancien côté Dart n'existe plus, personne ne piloterait
            // le flux en cours.
            stopPlayback()
            events = null
        }
        this.messenger = messenger
        MethodChannel(messenger, METHODS).setMethodCallHandler { call, result ->
            when (call.method) {
                "play" -> {
                    val url = call.argument<String>("url").orEmpty()
                    if (url.isEmpty()) {
                        result.error("bad_url", "Adresse de flux vide", null)
                    } else {
                        val sid = call.argument<Number>("session")?.toInt() ?: (session + 1)
                        val hls = call.argument<Boolean>("hls") ?: false
                        val headers = HashMap<String, String>()
                        (call.argument<Map<String, Any?>>("headers") ?: emptyMap()).forEach { (k, v) ->
                            if (v != null) headers[k] = v.toString()
                        }
                        val vol = (call.argument<Number>("volume")?.toFloat() ?: 1f).coerceIn(0f, 1f)
                        try {
                            play(url, sid, hls, headers, vol)
                            result.success(sid)
                        } catch (e: Exception) {
                            result.error("play_failed", e.message, null)
                        }
                    }
                }
                "pause" -> {
                    player?.playWhenReady = false
                    result.success(null)
                }
                "resume" -> {
                    val p = player
                    if (p != null && p.playbackState != Player.STATE_IDLE) {
                        p.playWhenReady = true
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }
                "stop" -> {
                    stopPlayback()
                    result.success(null)
                }
                "setVolume" -> {
                    volume = (call.argument<Number>("volume")?.toFloat() ?: 1f).coerceIn(0f, 1f)
                    player?.volume = volume
                    result.success(null)
                }
                "visualizer" -> {
                    wantBands = call.argument<Boolean>("on") ?: false
                    syncBands()
                    result.success(null)
                }
                "release" -> {
                    releasePlayer()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, EVENTS).setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
                events = sink
                lastState = ""
                emitState()
                syncBands()
            }

            override fun onCancel(arguments: Any?) {
                events = null
                syncBands()
            }
        })
    }

    // ── Lecture ─────────────────────────────────────────────────────────────────
    private fun play(url: String, sid: Int, hls: Boolean, headers: Map<String, String>, vol: Float) {
        val ctx = appContext ?: throw IllegalStateException("moteur radio non initialisé")
        main.removeCallbacks(idleRelease)
        val p = player ?: build(ctx).also { player = it }
        // L'ancien flux s'arrête d'abord (ses derniers événements ne portent plus d'élément
        // courant : ignorés), puis la nouvelle session commence.
        p.playWhenReady = false
        p.stop()
        p.clearMediaItems()
        session = sid
        lastState = ""
        pwrReason = Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST
        spectrum.reset()
        volume = vol
        p.volume = vol
        val item = MediaItem.Builder()
            .setUri(url)
            .setMediaId("radio-$sid")
            .apply { if (hls) setMimeType(MimeTypes.APPLICATION_M3U8) }
            .build()
        val dataSources = dataSourceFactory(ctx, headers)
        val source = if (hls) {
            HlsMediaSource.Factory(dataSources).createMediaSource(item)
        } else {
            ProgressiveMediaSource.Factory(dataSources).createMediaSource(item)
        }
        p.setMediaSource(source)
        p.playWhenReady = true
        p.prepare()
        emitState()
    }

    private fun stopPlayback() {
        val p = player ?: return
        p.playWhenReady = false
        p.stop()
        p.clearMediaItems()
        lastState = ""
        syncBands()
        main.removeCallbacks(idleRelease)
        main.postDelayed(idleRelease, IDLE_RELEASE_MS)
    }

    private val idleRelease = Runnable { releasePlayer() }

    private fun releasePlayer() {
        main.removeCallbacks(idleRelease)
        main.removeCallbacks(bandsTick)
        bandsRunning = false
        spectrum.enabled = false
        val p = player ?: return
        player = null
        try {
            p.removeListener(listener)
            p.release()
        } catch (_: Exception) {
        }
    }

    /** Agent HTTP HONNÊTE (« CineVault/2.46.1 (Android 14; radio) AndroidXMedia3/1.9.2 »). */
    private fun userAgent(ctx: Context): String {
        val version = try {
            @Suppress("DEPRECATION")
            ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName ?: ""
        } catch (_: Exception) {
            ""
        }
        val app = if (version.isEmpty()) "CineVault" else "CineVault/$version"
        return "$app (Android ${Build.VERSION.RELEASE}; radio) ${MediaLibraryInfo.VERSION_SLASHY}"
    }

    private fun dataSourceFactory(ctx: Context, headers: Map<String, String>): DataSource.Factory {
        var ua = userAgent(ctx)
        val extra = HashMap<String, String>()
        for ((k, v) in headers) {
            if (k.equals("User-Agent", ignoreCase = true)) ua = v else extra[k] = v
        }
        val http = DefaultHttpDataSource.Factory()
            .setUserAgent(ua)
            .setAllowCrossProtocolRedirects(true)   // http → https (et l'inverse) entre serveurs
            .setConnectTimeoutMs(10_000)
            .setReadTimeoutMs(15_000)
            .setDefaultRequestProperties(extra)
        return StwRangeDataSource.Factory(http)
    }

    private fun build(ctx: Context): ExoPlayer {
        val renderers = object : DefaultRenderersFactory(ctx) {
            override fun buildAudioSink(
                context: Context,
                enableFloatOutput: Boolean,
                enableAudioTrackPlaybackParams: Boolean,
            ): AudioSink {
                // Sortie FLOTTANTE = les processeurs sont court-circuités (plus de spectre) :
                // la radio reste en PCM 16 bits, ce qui ne change rien à l'oreille.
                val sink = DefaultAudioSink.Builder(context)
                    .setEnableFloatOutput(false)
                    .setEnableAudioTrackPlaybackParams(enableAudioTrackPlaybackParams)
                    .setAudioProcessors(arrayOf(TeeAudioProcessor(spectrum)))
                    .build()
                return RadioSpectrum.ClockSink(sink, spectrum)
            }
        }
        val attrs = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
            .build()
        return ExoPlayer.Builder(ctx, renderers)
            .setAudioAttributes(attrs, /* handleAudioFocus= */ true)
            .setHandleAudioBecomingNoisy(true)
            .setWakeMode(C.WAKE_MODE_NETWORK)
            .build()
            .also { it.addListener(listener) }
    }

    // ── État → Flutter ──────────────────────────────────────────────────────────
    private fun isCurrent(p: Player): Boolean = p.currentMediaItem?.mediaId == "radio-$session"

    private fun send(m: Map<String, Any?>) {
        try {
            events?.success(m)
        } catch (_: Exception) {
        }
    }

    private fun emitState() {
        val p = player ?: return
        if (!isCurrent(p)) return
        val state = when (p.playbackState) {
            Player.STATE_BUFFERING -> "buffering"
            Player.STATE_READY -> "ready"
            Player.STATE_ENDED -> "ended"
            else -> "idle"
        }
        val playing = p.isPlaying
        val why = when {
            playing || p.playbackState != Player.STATE_READY -> ""
            !p.playWhenReady -> when (pwrReason) {
                Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_FOCUS_LOSS -> "focus"
                Player.PLAY_WHEN_READY_CHANGE_REASON_AUDIO_BECOMING_NOISY -> "noisy"
                Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST -> "user"
                else -> "other"
            }
            p.playbackSuppressionReason == Player.PLAYBACK_SUPPRESSION_REASON_TRANSIENT_AUDIO_FOCUS_LOSS -> "transient"
            p.playbackSuppressionReason != Player.PLAYBACK_SUPPRESSION_REASON_NONE -> "other"
            else -> ""
        }
        val key = "$session|$state|$playing|$why"
        if (key == lastState) return
        lastState = key
        send(mapOf("t" to "state", "s" to session, "state" to state, "playing" to playing, "why" to why))
    }

    private val listener = object : Player.Listener {
        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            pwrReason = reason
        }

        override fun onEvents(player: Player, events: Player.Events) {
            if (events.containsAny(
                    Player.EVENT_PLAYBACK_STATE_CHANGED,
                    Player.EVENT_PLAY_WHEN_READY_CHANGED,
                    Player.EVENT_IS_PLAYING_CHANGED,
                    Player.EVENT_PLAYBACK_SUPPRESSION_REASON_CHANGED,
                )
            ) {
                emitState()
                syncBands()
            }
        }

        override fun onPlayerError(error: PlaybackException) {
            val p = player ?: return
            if (!isCurrent(p)) return
            // Direct HLS trop en retard sur la fenêtre (réseau lent, longue pause) : on
            // revient au direct au lieu d'échouer.
            if (error.errorCode == PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW) {
                p.seekToDefaultPosition()
                p.prepare()
                return
            }
            var http = 0
            var c: Throwable? = error.cause
            while (c != null) {
                if (c is HttpDataSource.InvalidResponseCodeException) {
                    http = c.responseCode
                    break
                }
                c = c.cause
            }
            send(
                mapOf(
                    "t" to "error",
                    "s" to session,
                    "code" to error.errorCodeName,
                    "http" to http,
                    "message" to (error.message ?: ""),
                )
            )
        }
    }

    // ── Bandes de fréquences (visualiseur) ──────────────────────────────────────
    private fun syncBands() {
        val p = player
        spectrum.enabled = wantBands && events != null && p != null
        val playing = p != null && p.isPlaying
        if (spectrum.enabled && playing && !bandsRunning) {
            bandsRunning = true
            main.removeCallbacks(bandsTick)
            main.post(bandsTick)
        }
    }

    // Fil principal, ~30 fois/s : en lecture, le spectre de ce qu'on ENTEND (calé sur la
    // position de sortie) ; à l'arrêt, les barres retombent puis la boucle s'arrête.
    private val bandsTick = object : Runnable {
        override fun run() {
            if (!bandsRunning) return
            val p = player
            val live = p != null && p.isPlaying && spectrum.enabled
            val v = spectrum.nextFrame(live, volume)
            if (v != null && events != null) send(mapOf("t" to "bands", "s" to session, "v" to v))
            if (!live && spectrum.atRest) {
                bandsRunning = false
                return
            }
            main.postDelayed(this, FRAME_MS)
        }
    }
}

/**
 * StreamTheWorld (CKOI, 98,5, Rouge, Énergie, CJAD, TSN… = la plupart des radios du
 * Québec) : sans « Range: bytes=0- », leurs serveurs COUPENT après 32 Ko (~4 s de son) dès
 * que l'agent ressemble à un navigateur, et ExoPlayer n'envoie pas de Range à la position 0.
 * On l'ajoute pour ces hôtes SEULEMENT (Leanstream — Q107, Boom, Z95.3 — répond 403 à ce
 * Range). Redirection playerservices.streamtheworld.com → NNNNN.live.streamtheworld.com :
 * DefaultHttpDataSource la suit lui-même (allowCrossProtocolRedirects) et renvoie les mêmes
 * en-têtes à chaque saut. Une adresse d'un AUTRE hôte qui aboutit chez StreamTheWorld est
 * rouverte, sur son adresse finale, avec l'en-tête.
 */
@OptIn(UnstableApi::class)
internal class StwRangeDataSource(private val upstream: DataSource) : DataSource {
    class Factory(private val upstream: DataSource.Factory) : DataSource.Factory {
        override fun createDataSource(): DataSource = StwRangeDataSource(upstream.createDataSource())
    }

    companion object {
        private val RANGE = mapOf("Range" to "bytes=0-")

        fun isStw(uri: Uri?): Boolean {
            val h = uri?.host?.lowercase() ?: return false
            return h == "streamtheworld.com" || h.endsWith(".streamtheworld.com")
        }
    }

    override fun addTransferListener(transferListener: TransferListener) {
        upstream.addTransferListener(transferListener)
    }

    override fun open(dataSpec: DataSpec): Long {
        // Position 0, longueur inconnue (début d'un direct) : c'est là qu'ExoPlayer n'envoie
        // aucun Range. Ailleurs (reprise après coupure), il envoie « bytes=N- » lui-même.
        val atStart = dataSpec.position == 0L && dataSpec.length == C.LENGTH_UNSET.toLong()
        if (atStart && isStw(dataSpec.uri)) return upstream.open(dataSpec.withAdditionalHeaders(RANGE))
        val length = upstream.open(dataSpec)
        if (atStart) {
            val finalUri = upstream.uri
            if (finalUri != null && isStw(finalUri)) {
                try {
                    upstream.close()
                } catch (_: Exception) {
                }
                return upstream.open(dataSpec.withUri(finalUri).withAdditionalHeaders(RANGE))
            }
        }
        return length
    }

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int = upstream.read(buffer, offset, length)

    override fun getUri(): Uri? = upstream.uri

    override fun getResponseHeaders(): Map<String, List<String>> = upstream.responseHeaders

    override fun close() {
        upstream.close()
    }
}

/**
 * SPECTRE RÉEL de la radio : le PCM décodé passe par un TeeAudioProcessor (aucune
 * permission micro, pas d'android.media.audiofx.Visualizer).
 *
 *  - Fil de lecture d'ExoPlayer : le son (mixé en mono) est gardé dans un anneau d'~1,4 s,
 *    repéré dans le temps grâce à l'horodatage des tampons ([ClockSink]).
 *  - Fil principal, à chaque image : fenêtres de 1024 échantillons (Hann) qui finissent à
 *    la POSITION DE SORTIE (ce qu'on entend, latence de l'AudioTrack déduite : les barres
 *    tombent sur le temps, pas ~0,3 s avant), une tous les 512 échantillons depuis l'image
 *    précédente (aucun coup de grosse caisse perdu), FFT radix-2 → 32 bandes en échelle
 *    logarithmique (40 Hz – 16 kHz, au moins une raie par bande) → dB corrigés « bruit
 *    rose » (+2,2 dB/octave au-dessus de 1 kHz) → normalisation DYNAMIQUE (référence = le
 *    plus fort récent, 30 dB de plage) + accent des attaques (écart à la moyenne lente de
 *    la bande) → lissage attaque rapide / relâche lente → × volume (fondu de la minuterie).
 */
@OptIn(UnstableApi::class)
internal class RadioSpectrum : TeeAudioProcessor.AudioBufferSink {
    companion object {
        const val BANDS = 32
        private const val N = 1024
        private const val LOG2N = 10
        private const val HOP = 512
        private const val MAX_WIN = 4
        private const val RING = 1 shl 16
        private const val RING_MASK = RING - 1
        private const val F_LO = 40.0
        private const val F_HI = 16_000.0
        private const val RANGE_DB = 30.0
        private const val AGC_FALL_DB = 0.25          // par image (~7,5 dB/s)
        private const val AGC_MIN_DB = 18.0           // jamais plus fort que ça : le souffle reste bas
        private const val ATTACK = 0.7
        private const val RELEASE = 0.2
    }

    /** Horloge : PTS du tampon en cours d'écriture + position de sortie (ce qu'on entend). */
    class ClockSink(sink: AudioSink, private val spectrum: RadioSpectrum) : ForwardingAudioSink(sink) {
        override fun handleBuffer(buffer: ByteBuffer, presentationTimeUs: Long, encodedAccessUnitCount: Int): Boolean {
            spectrum.inputPtsUs = presentationTimeUs
            return super.handleBuffer(buffer, presentationTimeUs, encodedAccessUnitCount)
        }

        override fun getCurrentPositionUs(sourceEnded: Boolean): Long {
            val p = super.getCurrentPositionUs(sourceEnded)
            if (p != AudioSink.CURRENT_POSITION_NOT_SET) spectrum.notePlayed(p, audioTrackBufferSizeUs)
            return p
        }
    }

    private val lock = Any()

    /** Calcul voulu (Flutter écoute) : sinon le fil de lecture ne fait rien de plus. */
    @Volatile
    var enabled = false

    @Volatile
    var inputPtsUs = C.TIME_UNSET

    // ── Partagé (sous verrou) ─────────────────────────────────────────────────
    private val ring = FloatArray(RING)
    private var written = 0L
    private var sampleRate = 0
    private var channels = 0
    private var bytesPerSample = 0
    private var refIndex = 0L
    private var refUs = C.TIME_UNSET
    private var lastPts = C.TIME_UNSET
    private var playedUs = C.TIME_UNSET
    private var playedAtNs = 0L
    private var latencyUs = 0L
    private var bandLo = IntArray(BANDS)
    private var bandHi = IntArray(BANDS)
    private var weightDb = DoubleArray(BANDS)

    // ── Fil principal seulement ───────────────────────────────────────────────
    private val windows = Array(MAX_WIN) { FloatArray(N) }
    private val re = DoubleArray(N)
    private val im = DoubleArray(N)
    private val hann = DoubleArray(N) { 0.5 - 0.5 * cos(2.0 * PI * it / (N - 1)) }
    private val cosT = DoubleArray(N / 2) { cos(2.0 * PI * it / N) }
    private val sinT = DoubleArray(N / 2) { sin(2.0 * PI * it / N) }
    private val rev = IntArray(N) { Integer.reverse(it) ushr (32 - LOG2N) }
    private val power = DoubleArray(BANDS)
    private val db = DoubleArray(BANDS)
    private val avg = DoubleArray(BANDS)
    private val level = DoubleArray(BANDS)
    private var primed = false
    private var agcDb = AGC_MIN_DB
    private var lastEnd = -1L

    /** Barres retombées à zéro (dernière image nulle déjà envoyée). */
    var atRest = true
        private set

    /** Nouvelle radio : barres à zéro, normalisation repartie de rien. */
    fun reset() {
        level.fill(0.0)
        avg.fill(0.0)
        primed = false
        agcDb = AGC_MIN_DB
        lastEnd = -1L
        atRest = true
    }

    override fun flush(sampleRateHz: Int, channelCount: Int, encoding: Int) {
        synchronized(lock) {
            sampleRate = sampleRateHz
            channels = channelCount
            bytesPerSample = when (encoding) {
                C.ENCODING_PCM_16BIT -> 2
                C.ENCODING_PCM_FLOAT -> 4
                else -> 0                              // format inattendu : pas de spectre
            }
            written = 0L
            refIndex = 0L
            refUs = C.TIME_UNSET
            lastPts = C.TIME_UNSET
            playedUs = C.TIME_UNSET
            lastEnd = -1L
            if (sampleRateHz > 0) buildBands(sampleRateHz)
        }
    }

    override fun handleBuffer(buffer: ByteBuffer) {
        if (!enabled) return
        synchronized(lock) {
            val sr = sampleRate
            val ch = channels
            val bps = bytesPerSample
            if (sr <= 0 || ch <= 0 || bps == 0) return
            val frameSize = bps * ch
            val b = buffer.order(ByteOrder.nativeOrder())
            val start = b.position()
            val frames = (b.limit() - start) / frameSize
            if (frames <= 0) return
            // Horodatage : PTS du tampon (ClockSink) ; on ne se recale que sur un vrai saut,
            // comme le fait DefaultAudioSink, pour suivre exactement sa propre horloge.
            val pts = inputPtsUs
            if (pts != C.TIME_UNSET && pts != lastPts) {
                lastPts = pts
                val expected = if (refUs == C.TIME_UNSET) C.TIME_UNSET
                else refUs + (written - refIndex) * 1_000_000L / sr
                if (expected == C.TIME_UNSET || abs(pts - expected) > 100_000L) {
                    refUs = pts
                    refIndex = written
                }
            }
            var w = (written and RING_MASK.toLong()).toInt()
            var off = start
            val inv = 1f / ch
            for (i in 0 until frames) {
                var s = 0f
                if (bps == 2) {
                    for (c in 0 until ch) s += b.getShort(off + 2 * c) * (1f / 32768f)
                } else {
                    for (c in 0 until ch) s += b.getFloat(off + 4 * c)
                }
                ring[w] = s * inv
                w = (w + 1) and RING_MASK
                off += frameSize
            }
            written += frames
        }
    }

    fun notePlayed(positionUs: Long, bufferSizeUs: Long) {
        synchronized(lock) {
            playedUs = positionUs
            playedAtNs = SystemClock.elapsedRealtimeNanos()
            if (bufferSizeUs > 0) latencyUs = bufferSizeUs
        }
    }

    // Bandes logarithmiques, au moins une raie FFT chacune (graves : 43 Hz par raie).
    private fun buildBands(sr: Int) {
        val hi = min(F_HI, sr / 2.0 * 0.92)
        val lo = min(F_LO, hi / 4)
        val maxEdge = N / 2
        val edges = IntArray(BANDS + 1)
        for (i in 0..BANDS) {
            val f = lo * (hi / lo).pow(i.toDouble() / BANDS)
            edges[i] = (f * N / sr).roundToInt()
        }
        edges[0] = max(1, edges[0])
        for (i in 1..BANDS) edges[i] = max(edges[i], edges[i - 1] + 1)
        if (edges[BANDS] > maxEdge) {
            edges[BANDS] = maxEdge
            for (i in BANDS - 1 downTo 0) edges[i] = min(edges[i], edges[i + 1] - 1)
        }
        val newLo = IntArray(BANDS)
        val newHi = IntArray(BANDS)
        val newW = DoubleArray(BANDS)
        for (b in 0 until BANDS) {
            val l = max(1, edges[b])
            val h = max(l + 1, edges[b + 1])
            newLo[b] = l
            newHi[b] = h
            var pink = 0.0
            for (k in l until h) pink += 1.0 / k
            val fc = sqrt(l.toDouble() * h) * sr / N
            val tilt = if (fc > 1000.0) 2.2 * ln(fc / 1000.0) / ln(2.0) else 0.0
            newW[b] = -10.0 * log10(pink) + tilt
        }
        bandLo = newLo
        bandHi = newHi
        weightDb = newW
    }

    /** Index (exclu) du dernier échantillon ENTENDU ; -1 = inconnu. Sous verrou. */
    private fun heardIndex(): Long {
        val sr = sampleRate
        if (sr <= 0 || written < N) return -1L
        val oldest = written - RING + N
        var end = -1L
        if (refUs != C.TIME_UNSET && playedUs != C.TIME_UNSET) {
            val ahead = ((SystemClock.elapsedRealtimeNanos() - playedAtNs) / 1000L).coerceIn(0L, 250_000L)
            end = refIndex + (playedUs + ahead - refUs) * sr / 1_000_000L
        }
        // Horloge hors de l'anneau (saut de flux, début) : le plus récent moins la latence
        // de sortie.
        if (end > written || end < oldest) end = written - latencyUs * sr / 1_000_000L
        return if (end >= N && end >= oldest) end else -1L
    }

    /**
     * Image suivante (fil principal) : 32 valeurs 0..1, ou null quand les barres sont déjà
     * au repos (rien à envoyer). [live] = le son sort et Flutter veut les bandes.
     */
    fun nextFrame(live: Boolean, volume: Float): DoubleArray? {
        var count = 0
        var lo: IntArray
        var hi: IntArray
        var weight: DoubleArray
        synchronized(lock) {
            lo = bandLo
            hi = bandHi
            weight = weightDb
            if (live && bytesPerSample != 0) {
                val end = heardIndex()
                if (end > 0) {
                    // Fenêtres de lastEnd à end, tous les HOP échantillons (MAX_WIN au plus).
                    val from = if (lastEnd < 0 || lastEnd > end || end - lastEnd > MAX_WIN.toLong() * HOP) end - HOP else lastEnd
                    val oldest = max(0L, written - RING)
                    var e = end
                    while (e > from && count < MAX_WIN && e - N >= oldest) {
                        val dst = windows[count]
                        var idx = ((e - N) and RING_MASK.toLong()).toInt()
                        for (i in 0 until N) {
                            dst[i] = ring[idx]
                            idx = (idx + 1) and RING_MASK
                        }
                        count++
                        e -= HOP
                    }
                    lastEnd = end
                }
            } else {
                lastEnd = -1L
            }
        }
        val v = volume.toDouble().coerceIn(0.0, 1.0)
        if (count > 0) {
            power.fill(0.0)
            for (wi in 0 until count) {
                val src = windows[wi]
                for (i in 0 until N) {
                    re[i] = src[i] * hann[i]
                    im[i] = 0.0
                }
                fft()
                for (b in 0 until BANDS) {
                    var s = 0.0
                    for (k in lo[b] until hi[b]) s += re[k] * re[k] + im[k] * im[k]
                    if (s > power[b]) power[b] = s
                }
            }
            var peak = -1e9
            for (b in 0 until BANDS) {
                db[b] = 10.0 * log10(power[b] + 1e-10) + weight[b]
                if (db[b] > peak) peak = db[b]
            }
            agcDb = max(peak, max(agcDb - AGC_FALL_DB, AGC_MIN_DB))
            val floor = agcDb - RANGE_DB
            if (!primed) {
                for (b in 0 until BANDS) avg[b] = db[b]
                primed = true
            }
            for (b in 0 until BANDS) {
                val x = ((db[b] - floor) / RANGE_DB).coerceIn(0.0, 1.0)
                avg[b] += (db[b] - avg[b]) * 0.06
                val punch = ((db[b] - avg[b]) / 8.0).coerceIn(0.0, 1.0)
                val target = (0.78 * x + 0.32 * punch * x).coerceIn(0.0, 1.0)
                val c = level[b]
                level[b] = c + (target - c) * (if (target > c) ATTACK else RELEASE)
            }
            atRest = false
            return DoubleArray(BANDS) { (level[it] * v).coerceIn(0.0, 1.0) }
        }
        // Pas de son nouveau (pause, coupure, format inconnu) : les barres retombent, une
        // dernière image nulle, puis plus rien (Flutter reprend alors son animation calme).
        var any = false
        for (b in 0 until BANDS) {
            level[b] *= (1.0 - RELEASE)
            if (level[b] > 0.01) any = true
        }
        if (any) {
            atRest = false
            return DoubleArray(BANDS) { (level[it] * v).coerceIn(0.0, 1.0) }
        }
        if (atRest) return null
        atRest = true
        level.fill(0.0)
        return DoubleArray(BANDS)
    }

    // FFT radix-2 en place sur (re, im), N = 1024.
    private fun fft() {
        for (i in 0 until N) {
            val j = rev[i]
            if (j > i) {
                val tr = re[i]
                re[i] = re[j]
                re[j] = tr
                val ti = im[i]
                im[i] = im[j]
                im[j] = ti
            }
        }
        var size = 2
        while (size <= N) {
            val half = size shr 1
            val step = N / size
            var start = 0
            while (start < N) {
                var k = 0
                for (j in start until start + half) {
                    val l = j + half
                    val wr = cosT[k]
                    val wi = -sinT[k]
                    val tr = wr * re[l] - wi * im[l]
                    val ti = wr * im[l] + wi * re[l]
                    re[l] = re[j] - tr
                    im[l] = im[j] - ti
                    re[j] += tr
                    im[j] += ti
                    k += step
                }
                start += size
            }
            size = size shl 1
        }
    }
}
