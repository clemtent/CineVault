package com.cinevault.cinevault

import android.content.ContentUris
import android.content.Context
import android.media.MediaMetadataRetriever
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.FileInputStream
import java.util.concurrent.Executors

/**
 * MUSIQUE LOCALE (« Sur cet appareil ») — pont natif vers MediaStore.
 *
 * 100 % natif (aucune dépendance tierce, zéro risque de build) :
 *  - scan     : énumère les fichiers audio du téléphone/tablette + métadonnées ;
 *  - artwork  : pochette EMBARQUÉE (tous formats) via MediaMetadataRetriever, par ID ;
 *  - lyrics   : paroles EMBARQUÉES (frame ID3v2 USLT des MP3), sinon null.
 *
 * Les appels lourds tournent hors du thread UI ; les résultats reviennent sur le main.
 */
object LocalMusicChannel {
    private const val CHANNEL = "cinevault/local_music"
    private val main = Handler(Looper.getMainLooper())
    // Pool BORNÉ (3 threads) partagé : un défilement rapide d'une grosse biblio ne crée plus
    // des dizaines de MediaMetadataRetriever natifs simultanés (rafale = jank sur appareil faible).
    private val pool = Executors.newFixedThreadPool(3)

    fun register(context: Context, messenger: BinaryMessenger) {
        val appCtx = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "scan" -> bg {
                    try {
                        val list = scan(appCtx)
                        main.post { result.success(list) }
                    } catch (e: Exception) {
                        main.post { result.error("scan_error", e.message, null) }
                    }
                }
                "artwork" -> {
                    val id = argLong(call.argument<Any?>("id"))
                    val path = call.argument<String>("path")
                    bg {
                        val bytes = artwork(appCtx, id, path)
                        main.post { result.success(bytes) }
                    }
                }
                "lyrics" -> {
                    val id = argLong(call.argument<Any?>("id"))
                    val path = call.argument<String>("path")
                    bg {
                        val lrc = lyrics(appCtx, id, path)
                        main.post { result.success(lrc) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun bg(block: () -> Unit) = pool.execute(block)

    private fun argLong(v: Any?): Long? = when (v) {
        is Int -> v.toLong()
        is Long -> v
        is Number -> v.toLong()
        else -> null
    }

    // ── Énumération MediaStore (audio « musique » uniquement) ────────────────────
    private fun scan(context: Context): List<HashMap<String, Any?>> {
        val out = ArrayList<HashMap<String, Any?>>()
        val uri = MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
        val proj = arrayOf(
            MediaStore.Audio.Media._ID,
            MediaStore.Audio.Media.TITLE,
            MediaStore.Audio.Media.ARTIST,
            MediaStore.Audio.Media.ALBUM,
            MediaStore.Audio.Media.ALBUM_ID,
            MediaStore.Audio.Media.DURATION,
            MediaStore.Audio.Media.DATA,
            MediaStore.Audio.Media.YEAR,
            MediaStore.Audio.Media.TRACK,
            MediaStore.Audio.Media.MIME_TYPE,
            MediaStore.Audio.Media.SIZE,
        )
        val sel = "${MediaStore.Audio.Media.IS_MUSIC} != 0"
        val sort = "${MediaStore.Audio.Media.TITLE} COLLATE NOCASE ASC"
        context.contentResolver.query(uri, proj, sel, null, sort)?.use { c ->
            val iId = c.getColumnIndexOrThrow(MediaStore.Audio.Media._ID)
            val iTitle = c.getColumnIndexOrThrow(MediaStore.Audio.Media.TITLE)
            val iArtist = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ARTIST)
            val iAlbum = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM)
            val iAlbumId = c.getColumnIndexOrThrow(MediaStore.Audio.Media.ALBUM_ID)
            val iDur = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DURATION)
            val iData = c.getColumnIndexOrThrow(MediaStore.Audio.Media.DATA)
            val iYear = c.getColumnIndexOrThrow(MediaStore.Audio.Media.YEAR)
            val iTrack = c.getColumnIndexOrThrow(MediaStore.Audio.Media.TRACK)
            val iMime = c.getColumnIndexOrThrow(MediaStore.Audio.Media.MIME_TYPE)
            val iSize = c.getColumnIndexOrThrow(MediaStore.Audio.Media.SIZE)
            while (c.moveToNext()) {
                val dur = if (c.isNull(iDur)) 0L else c.getLong(iDur)
                // IS_MUSIC exclut déjà sonneries/notifs/alarmes ; on ne coupe que les tout
                // petits sons d'UI (< 5 s) — jamais un vrai titre.
                if (dur in 1..5000) continue
                val m = HashMap<String, Any?>()
                m["id"] = c.getLong(iId)
                m["title"] = c.getString(iTitle) ?: ""
                m["artist"] = c.getString(iArtist) ?: ""
                m["album"] = c.getString(iAlbum) ?: ""
                m["albumId"] = c.getLong(iAlbumId)
                m["duration"] = dur
                m["path"] = c.getString(iData) ?: ""
                m["year"] = if (c.isNull(iYear)) 0 else c.getInt(iYear)
                m["track"] = if (c.isNull(iTrack)) 0 else c.getInt(iTrack)
                m["mime"] = c.getString(iMime) ?: ""
                m["size"] = if (c.isNull(iSize)) 0L else c.getLong(iSize)
                out.add(m)
            }
        }
        return out
    }

    // ── Pochette EMBARQUÉE (tous formats) via le fichier — content URI (scoped-safe) ──
    private fun artwork(context: Context, id: Long?, path: String?): ByteArray? {
        val mmr = MediaMetadataRetriever()
        try {
            if (id != null) {
                val u = ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, id)
                mmr.setDataSource(context, u)
            } else if (!path.isNullOrEmpty()) {
                mmr.setDataSource(path)
            } else return null
            return mmr.embeddedPicture
        } catch (_: Exception) {
            return null
        } finally {
            try { mmr.release() } catch (_: Exception) {}
        }
    }

    // ── Paroles EMBARQUÉES : frame ID3v2 USLT (MP3). Sinon null. ─────────────────
    private fun lyrics(context: Context, id: Long?, path: String?): String? {
        try {
            val ins = when {
                id != null -> context.contentResolver.openInputStream(
                    ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, id))
                !path.isNullOrEmpty() -> FileInputStream(path)
                else -> null
            } ?: return null
            ins.use { s ->
                val h = ByteArray(10)
                if (readFully(s, h, 10) != 10) return null
                if (h[0] != 'I'.code.toByte() || h[1] != 'D'.code.toByte() || h[2] != '3'.code.toByte()) return null
                val ver = h[3].toInt() and 0xFF
                val flags = h[5].toInt() and 0xFF
                if (flags and 0x80 != 0) return null   // désynchronisation : non gérée (rare)
                val size = syncsafe(h, 6)
                if (size <= 0 || size > 8 * 1024 * 1024) return null
                val tag = ByteArray(size)
                if (readFully(s, tag, size) < size) return null
                var i = 0
                // Saute un éventuel EXTENDED HEADER (v2.4 : taille syncsafe qui s'inclut ;
                // v2.3 : taille be32 HORS champ de 4 octets).
                if (flags and 0x40 != 0) {
                    i = if (ver >= 4) syncsafe(tag, 0) else 4 + be32(tag, 0)
                    if (i < 0 || i >= size) return null
                }
                // ID3v2.2 : id 3 car., taille 3 octets, en-tête 6 ; frame « ULT ». Sinon 4/4/10, « USLT ».
                val v2 = ver == 2
                val hdr = if (v2) 6 else 10
                val idLen = if (v2) 3 else 4
                val target = if (v2) "ULT" else "USLT"
                while (i + hdr <= size) {
                    val fid = String(tag, i, idLen, Charsets.ISO_8859_1)
                    if (fid[0].code == 0) break
                    val fsize = when {
                        v2 -> ((tag[i + 3].toInt() and 0xFF) shl 16) or
                            ((tag[i + 4].toInt() and 0xFF) shl 8) or (tag[i + 5].toInt() and 0xFF)
                        ver >= 4 -> syncsafe(tag, i + 4)
                        else -> be32(tag, i + 4)
                    }
                    if (fsize <= 0 || i + hdr + fsize > size) break
                    if (fid == target) return parseUslt(tag, i + hdr, fsize)
                    i += hdr + fsize
                }
            }
        } catch (_: Exception) {}
        return null
    }

    private fun parseUslt(b: ByteArray, off: Int, len: Int): String? {
        if (len < 5) return null
        val enc = b[off].toInt() and 0xFF
        var p = off + 4                    // enc(1) + lang(3)
        val end = off + len
        // saute le descripteur (terminé par null, 1 ou 2 octets selon l'encodage)
        if (enc == 1 || enc == 2) {
            while (p + 1 < end && !(b[p].toInt() == 0 && b[p + 1].toInt() == 0)) p += 2
            p += 2
        } else {
            while (p < end && b[p].toInt() != 0) p++
            p += 1
        }
        if (p >= end) return null
        val charset = when (enc) {
            0 -> Charsets.ISO_8859_1
            1 -> Charsets.UTF_16
            2 -> Charsets.UTF_16BE
            else -> Charsets.UTF_8
        }
        val text = String(b, p, end - p, charset).trim { it <= ' ' || it == ' ' }
        return text.ifEmpty { null }
    }

    private fun readFully(s: java.io.InputStream, buf: ByteArray, n: Int): Int {
        var read = 0
        while (read < n) {
            val r = s.read(buf, read, n - read)
            if (r < 0) break
            read += r
        }
        return read
    }

    private fun syncsafe(b: ByteArray, o: Int): Int =
        ((b[o].toInt() and 0x7F) shl 21) or ((b[o + 1].toInt() and 0x7F) shl 14) or
            ((b[o + 2].toInt() and 0x7F) shl 7) or (b[o + 3].toInt() and 0x7F)

    private fun be32(b: ByteArray, o: Int): Int =
        ((b[o].toInt() and 0xFF) shl 24) or ((b[o + 1].toInt() and 0xFF) shl 16) or
            ((b[o + 2].toInt() and 0xFF) shl 8) or (b[o + 3].toInt() and 0xFF)
}
