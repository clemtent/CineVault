package com.cinevault.cinevault

import android.app.ActivityManager
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.app.UiModeManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Rect
import android.graphics.drawable.Icon
import android.media.AudioManager
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.StatFs
import android.provider.Settings
import android.util.Rational
import android.view.Display
import android.view.WindowManager
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import com.ryanheise.audioservice.AudioServiceActivity

// AudioServiceActivity (⊂ FlutterActivity) : requis pour la MediaSession audio_service.
class MainActivity : AudioServiceActivity() {
    private val deviceWorker = Executors.newSingleThreadExecutor { task ->
        Thread(task, "cv-video-capabilities").apply { isDaemon = true }
    }
    private val pipChannel = "cinevault/pip"
    private val controlAction = "com.cinevault.PIP_CONTROL"
    private var channel: MethodChannel? = null
    private var tvHomeChannel: MethodChannel? = null
    private var invitationChannel: MethodChannel? = null
    private var pendingInvitation: String? = null
    private var receiver: BroadcastReceiver? = null
    private var ratioW = 16
    private var ratioH = 9
    // Auto-PiP : quand un film est en lecture, quitter l'app (bouton Accueil) bascule
    // AUTOMATIQUEMENT en fenêtre flottante (comme YouTube). Piloté par le lecteur Flutter.
    private var autoPip = false
    private var autoPlaying = true

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Musique locale (« Sur cet appareil ») : scan MediaStore + pochette/paroles embarquées.
        LocalMusicChannel.register(this, flutterEngine.dartExecutor.binaryMessenger)
        // RADIO EN DIRECT : lecteur natif (media3) + spectre RÉEL pour le visualiseur.
        RadioEngine.register(this, flutterEngine.dartExecutor.binaryMessenger)
        RemoteNoticeJob.register(this, flutterEngine.dartExecutor.binaryMessenger)
        NetworkRelease.register(this, flutterEngine.dartExecutor.binaryMessenger)
        invitationChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cinevault/invitations")
        invitationChannel?.setMethodCallHandler { call, result ->
            if (call.method == "take") {
                val initial = invitationUri(intent)
                val target = pendingInvitation ?: initial
                pendingInvitation = null
                if (initial != null) setIntent(Intent(this, MainActivity::class.java))
                result.success(target)
            } else result.notImplemented()
        }
        if (invitationUri(intent) != null) invitationChannel?.invokeMethod("available", null)
        tvHomeChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cinevault/tv-home")
        tvHomeChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "initialResume" -> {
                    val target = resumeUri(intent)
                    if (target != null) setIntent(Intent(this, MainActivity::class.java))
                    result.success(target)
                }
                "capability" -> result.success(TvWatchNext.capability(applicationContext))
                "sync" -> {
                    val programs = call.argument<List<Map<String, Any?>>>("programs") ?: emptyList()
                    deviceWorker.execute {
                        val updated = TvWatchNext.sync(applicationContext, programs)
                        runOnUiThread { if (!isDestroyed) result.success(updated) }
                    }
                }
                else -> result.notImplemented()
            }
        }
        // PROFIL D'APPAREIL : la vraie détection Android TV. Côté Dart, la largeur seule ne
        // suffit pas (une box 1080p en xhdpi fait 960 dp → prise pour une tablette) ; on
        // demande donc au SYSTÈME (mode d'UI « télévision » ou fonction leanback).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cinevault/device")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "profile" -> result.success(deviceProfile())
                    // Capacités vidéo RÉELLES (décodeurs + écran) : le lecteur ne demande la
                    // vraie 4K que si l'appareil sait la décoder et l'afficher.
                    "videoCaps" -> deviceWorker.execute {
                        val caps = try { videoCaps() } catch (_: Exception) { emptyMap<String, Any>() }
                        runOnUiThread { if (!isDestroyed) result.success(caps) }
                    }
                    // Radio coupée sans qu'on l'ait demandé : une AUTRE source a-t-elle pris
                    // le son (appli qui joue, appel) ? Non → le flux est tombé, on se reconnecte.
                    "audioBusy" -> result.success(audioBusy())
                    "unmeteredWifi" -> {
                        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                        val caps = manager?.getNetworkCapabilities(manager.activeNetwork)
                        result.success(caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
                            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED))
                    }
                    "downloadFreeBytes" -> result.success(StatFs(filesDir.absolutePath).availableBytes)
                    else -> result.notImplemented()
                }
            }
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, pipChannel)
        channel!!.setMethodCallHandler { call, result ->
            when (call.method) {
                "isSupported" -> result.success(
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                        packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
                )
                "enterPip" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        ratioW = (call.argument<Int>("width") ?: 16).coerceIn(1, 9999)
                        ratioH = (call.argument<Int>("height") ?: 9).coerceIn(1, 9999)
                        val playing = call.argument<Boolean>("playing") ?: true
                        result.success(enterPictureInPictureMode(buildParams(playing)))
                    } else result.success(false)
                }
                "updatePip" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        try { setPictureInPictureParams(buildParams(call.argument<Boolean>("playing") ?: true)) }
                        catch (_: Exception) {}
                    }
                    result.success(null)
                }
                "setAutoPip" -> {
                    autoPip = call.argument<Boolean>("enabled") ?: false
                    autoPlaying = call.argument<Boolean>("playing") ?: true
                    ratioW = (call.argument<Int>("width") ?: ratioW).coerceIn(1, 9999)
                    ratioH = (call.argument<Int>("height") ?: ratioH).coerceIn(1, 9999)
                    // Android 12+ : entrée AUTOMATIQUE gérée par le système (animation fluide
                    // depuis le geste Accueil) → on (dés)arme les paramètres tout de suite.
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        try { setPictureInPictureParams(buildParams(autoPlaying)) } catch (_: Exception) {}
                    }
                    result.success(null)
                }
                // ── Jauges du lecteur (glissements verticaux, PUI-13) ──
                // Luminosité de CETTE fenêtre seulement (0 → 1 ; -1 = rendre celle du
                // système) : aucune permission, rien ne change hors de l'app.
                "getBrightness" -> result.success(currentBrightness())
                "setBrightness" -> {
                    val v = call.argument<Number>("value")?.toDouble() ?: -1.0
                    try {
                        val lp = window.attributes
                        lp.screenBrightness = if (v < 0) WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                            else v.toFloat().coerceIn(0.01f, 1f)
                        window.attributes = lp
                    } catch (_: Exception) {}
                    result.success(null)
                }
                // Volume MÉDIA du système (comme les touches du téléphone), 0 → 1. null =
                // volume fixe (TV, boîtier) → le lecteur garde son propre volume.
                "getVolume" -> result.success(currentVolume())
                "setVolume" -> {
                    val v = (call.argument<Number>("value")?.toDouble() ?: 0.0).coerceIn(0.0, 1.0)
                    val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                    if (am == null || am.isVolumeFixed) {
                        result.success(null)
                    } else {
                        val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
                        val idx = Math.round(v * max).toInt().coerceIn(0, max)
                        try { am.setStreamVolume(AudioManager.STREAM_MUSIC, idx, 0) } catch (_: Exception) {}
                        result.success(if (max > 0) idx.toDouble() / max else null)
                    }
                }
                // La fenêtre flottante est-elle active ? Le lecteur Flutter en a besoin :
                // en PiP l'activité est « en pause » côté Android alors que la vidéo DOIT
                // continuer — sans ça la gestion arrière-plan couperait la lecture.
                "isInPip" -> result.success(
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && isInPictureInPictureMode
                )
                else -> result.notImplemented()
            }
        }
        registerControlReceiver()
        // Taille de la fenêtre changée (rotation, multi-fenêtre) : la zone vidéo annoncée au
        // système pour l'entrée AUTOMATIQUE en PiP (Android 12+) doit suivre.
        try {
            window.decorView.addOnLayoutChangeListener { _, l, t, r, b, ol, ot, orr, ob ->
                if (autoPip && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                    (r - l != orr - ol || b - t != ob - ot)) {
                    try { setPictureInPictureParams(buildParams(autoPlaying)) } catch (_: Exception) {}
                }
            }
        } catch (_: Exception) {}
    }

    private fun currentBrightness(): Double? = try {
        val cur = window.attributes.screenBrightness
        if (cur >= 0f) cur.toDouble()
        else (Settings.System.getInt(contentResolver, Settings.System.SCREEN_BRIGHTNESS) / 255.0).coerceIn(0.0, 1.0)
    } catch (_: Exception) { null }

    private fun currentVolume(): Double? = try {
        val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        if (am == null || am.isVolumeFixed) null
        else {
            val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC)
            if (max > 0) am.getStreamVolume(AudioManager.STREAM_MUSIC).toDouble() / max else null
        }
    } catch (_: Exception) { null }

    // Zone où la vidéo est dessinée (plein écran, ratio conservé = bandes noires) : le
    // système anime la fenêtre flottante DEPUIS cette zone (setSourceRectHint) au lieu de
    // réduire tout l'écran puis de recadrer — entrée en PiP fluide, sans saut.
    private fun videoRect(): Rect? {
        val v = window?.decorView ?: return null
        val w = v.width
        val h = v.height
        if (w <= 0 || h <= 0) return null
        val ar = ratioW.toDouble() / ratioH
        return if (w.toDouble() / h > ar) {
            val vw = (h * ar).toInt().coerceIn(1, w)
            val left = (w - vw) / 2
            Rect(left, 0, left + vw, h)
        } else {
            val vh = (w / ar).toInt().coerceIn(1, h)
            val top = (h - vh) / 2
            Rect(0, top, w, top + vh)
        }
    }

    // Android refuse un ratio PiP hors de [1:2,39 ; 2,39:1] (IllegalArgumentException) :
    // un film en 2,40 ou 2,76 (Scope, Ultra Panavision) ne doit pas faire échouer la bascule.
    private fun pipRatio(): Rational {
        val r = ratioW.toDouble() / ratioH
        return when {
            r > 2.39 -> Rational(239, 100)
            r < 1 / 2.39 -> Rational(100, 239)
            else -> Rational(ratioW, ratioH)
        }
    }

    // Lu UNE fois au démarrage par Dart (DeviceProfile.load). Chaque sonde est isolée :
    // un constructeur exotique qui lève une exception ne doit pas faire tomber les autres.
    /** Musique active ailleurs (autre lecteur), ou téléphonie / VoIP / sonnerie en cours. */
    private fun audioBusy(): Boolean = try {
        val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        am.isMusicActive || am.mode != AudioManager.MODE_NORMAL
    } catch (_: Exception) {
        false
    }

    private fun deviceProfile(): Map<String, Any> {
        val uiTv = try {
            val um = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
            um?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
        } catch (_: Exception) { false }
        val leanback = try {
            packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        } catch (_: Exception) { false }
        val touch = try {
            packageManager.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN)
        } catch (_: Exception) { true }
        // Appareil « peu de RAM » (Android Go, clés TV d'entrée de gamme) : Dart allège
        // alors les flous, les caches d'images et les préchargements.
        val lowRam = try {
            (getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager)?.isLowRamDevice ?: false
        } catch (_: Exception) { false }
        return mapOf(
            "isTv" to (uiTv || leanback),
            "uiModeTv" to uiTv,
            "leanback" to leanback,
            "touchscreen" to touch,
            "lowRam" to lowRam,
            "sdk" to Build.VERSION.SDK_INT,
        )
    }

    // CAPACITÉS VIDÉO (lues une fois par Dart, VideoCaps) : pour chaque codec (HEVC, H.264,
    // AV1, VP9) — décodeur MATÉRIEL présent ? 4K (3840×2160) acceptée par un décodeur
    // matériel ? 4K à 50 i/s ? HEVC 10 bits (Main10) ? — puis l'ÉCRAN : plus grande
    // définition PHYSIQUE disponible (une TV 4K dessine son interface en 1080p mais peut
    // afficher la vidéo en 4K) et HDR. Chaque sonde est isolée : un constructeur exotique
    // qui lève une exception ne fait pas tomber les autres.
    private fun videoCaps(): Map<String, Any> {
        val out = HashMap<String, Any>()
        val codecs = listOf(
            "hevc" to "video/hevc",
            "avc" to "video/avc",
            "av1" to "video/av01",
            "vp9" to "video/x-vnd.on2.vp9",
        )
        val infos: Array<MediaCodecInfo> = try {
            MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
        } catch (_: Exception) { emptyArray() }
        for ((key, mime) in codecs) {
            var hw = false
            var uhd = false
            var uhd50 = false
            var main10 = false
            var maxW = 0
            var maxH = 0
            for (info in infos) {
                try {
                    if (info.isEncoder) continue
                    if (info.supportedTypes.none { it.equals(mime, ignoreCase = true) }) continue
                    val caps = info.getCapabilitiesForType(mime)
                    val vc = caps.videoCapabilities ?: continue
                    val name = info.name.lowercase()
                    val isHw = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        info.isHardwareAccelerated
                    } else {
                        !(name.startsWith("omx.google.") || name.startsWith("c2.android.") ||
                            name.contains(".sw.") || name.endsWith(".sw"))
                    }
                    if (!isHw) continue   // décodage LOGICIEL de la 4K = saccades : ignoré
                    hw = true
                    val w = vc.supportedWidths.upper
                    val h = vc.supportedHeights.upper
                    if (w * h > maxW * maxH) { maxW = w; maxH = h }
                    if (vc.isSizeSupported(3840, 2160)) uhd = true
                    if (vc.areSizeAndRateSupported(3840, 2160, 50.0)) uhd50 = true
                    if (key == "hevc") {
                        for (pl in caps.profileLevels) {
                            if (pl.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10 ||
                                pl.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10HDR10) main10 = true
                        }
                    }
                } catch (_: Exception) {}
            }
            out[key] = mapOf("hw" to hw, "uhd" to uhd, "uhd50" to uhd50, "main10" to main10,
                "maxW" to maxW, "maxH" to maxH)
        }
        try {
            @Suppress("DEPRECATION")
            val d: Display? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) display else windowManager.defaultDisplay
            if (d != null) {
                var bw = 0
                var bh = 0
                for (m in d.supportedModes) {
                    if (m.physicalWidth * m.physicalHeight > bw * bh) { bw = m.physicalWidth; bh = m.physicalHeight }
                }
                out["displayW"] = bw
                out["displayH"] = bh
                out["modeW"] = d.mode.physicalWidth
                out["modeH"] = d.mode.physicalHeight
                val hdr = d.hdrCapabilities?.supportedHdrTypes ?: IntArray(0)
                out["hdr10"] = hdr.contains(Display.HdrCapabilities.HDR_TYPE_HDR10)
                out["dolbyVision"] = hdr.contains(Display.HdrCapabilities.HDR_TYPE_DOLBY_VISION)
            }
        } catch (_: Exception) {}
        return out
    }

    private fun registerControlReceiver() {
        if (receiver != null) return
        receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context?, intent: Intent?) {
                val name = when (intent?.getIntExtra("code", -1)) {
                    0 -> "rwd"; 1 -> "pause"; 2 -> "play"; 3 -> "fwd"; else -> null
                }
                if (name != null) channel?.invokeMethod("pipAction", name)
            }
        }
        val filter = IntentFilter(controlAction)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            registerReceiver(receiver, filter)
        }
    }

    private fun action(code: Int, title: String, iconRes: Int): RemoteAction {
        val intent = Intent(controlAction).setPackage(packageName).putExtra("code", code)
        var flags = PendingIntent.FLAG_UPDATE_CURRENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) flags = flags or PendingIntent.FLAG_IMMUTABLE
        val pi = PendingIntent.getBroadcast(this, code, intent, flags)
        return RemoteAction(Icon.createWithResource(this, iconRes), title, title, pi)
    }

    private fun buildParams(playing: Boolean): PictureInPictureParams {
        val b = PictureInPictureParams.Builder().setAspectRatio(pipRatio())
        videoRect()?.let { b.setSourceRectHint(it) }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // Entrée automatique (geste Accueil) : seulement quand un film est ouvert.
            b.setAutoEnterEnabled(autoPip)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            b.setActions(listOf(
                action(0, "Reculer 10 s", android.R.drawable.ic_media_rew),
                if (playing) action(1, "Pause", android.R.drawable.ic_media_pause)
                else action(2, "Lecture", android.R.drawable.ic_media_play),
                action(3, "Avancer 10 s", android.R.drawable.ic_media_ff),
            ))
        }
        return b.build()
    }

    // Entrée/sortie de la fenêtre flottante → on prévient Flutter tout de suite (il ne
    // doit pas confondre « PiP » et « app en arrière-plan »).
    override fun onPictureInPictureModeChanged(inPip: Boolean, newConfig: android.content.res.Configuration) {
        super.onPictureInPictureModeChanged(inPip, newConfig)
        channel?.invokeMethod("pipMode", inPip)
    }

    // Quitter l'app (Accueil / multitâche) pendant un film → fenêtre flottante automatique.
    // Android 12+ : c'est le système qui entre en PiP (setAutoEnterEnabled) — un appel
    // manuel en plus provoquait une double animation.
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (autoPip && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            try { enterPictureInPictureMode(buildParams(autoPlaying)) } catch (_: Exception) {}
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    private fun resumeUri(intent: Intent?): String? = intent?.data?.takeIf {
        (intent.action == Intent.ACTION_VIEW || intent.action == TvWatchNext.ACTION_RESUME) &&
            it.scheme == "cinevault" && it.host == "tv-resume"
    }?.toString()

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        invitationUri(intent)?.let { target ->
            pendingInvitation = target
            invitationChannel?.invokeMethod("available", null)
            return
        }
        val target = resumeUri(intent) ?: return
        tvHomeChannel?.invokeMethod("resume", target)
    }

    private fun invitationUri(intent: Intent?): String? = intent?.data?.takeIf {
        intent.action == Intent.ACTION_VIEW && it.scheme == "cinevault" && it.host == "invite" &&
            it.path in listOf("/list", "/room", "/jam") && it.toString().length <= 4096
    }?.toString()

    override fun onDestroy() {
        invitationChannel?.setMethodCallHandler(null)
        tvHomeChannel?.setMethodCallHandler(null)
        deviceWorker.shutdownNow()
        receiver?.let { try { unregisterReceiver(it) } catch (_: Exception) {} }
        receiver = null
        super.onDestroy()
    }
}
