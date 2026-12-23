package com.cinevault.cinevault

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URI
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.Signature
import java.security.spec.X509EncodedKeySpec
import java.util.concurrent.Executors

internal object NetworkRelease {
    private const val LIMIT = 512L * 1024L * 1024L
    private val executor = Executors.newSingleThreadExecutor()
    private val versionPattern = Regex("^[0-9]{1,5}\\.[0-9]{1,5}\\.[0-9]{1,5}$")
    private val digestPattern = Regex("^[a-f0-9]{64}$")
    @Volatile private var staged: Release? = null
    @Volatile private var sessionActive = false
    @Volatile var prompt: Intent? = null
    @Volatile private var retryAfter = 0L

    private data class Release(
        val origin: String,
        val build: Long,
        val file: File,
        val bytes: Long,
        val hash: String,
    )

    fun register(activity: MainActivity, messenger: BinaryMessenger) {
        MethodChannel(messenger, "cinevault/network-release").setMethodCallHandler { call, result ->
            val context = activity.applicationContext
            when (call.method) {
                "network" -> result.success(network(context))
                "settings" -> {
                    val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:${context.packageName}"))
                    result.success(runCatching { activity.startActivity(intent) }.isSuccess)
                }
                "stage", "apply" -> {
                    val base = call.argument<String>("base")
                    if (base == null) {
                        result.success("unavailable")
                        return@setMethodCallHandler
                    }
                    val confirmation = prompt
                    if (call.method == "apply" && confirmation != null) {
                        prompt = null
                        result.success(if (runCatching { activity.startActivity(confirmation) }.isSuccess)
                            "installing" else "unavailable")
                    } else executor.execute {
                        val state = runCatching {
                            if (call.method == "stage") stage(context, base) else apply(context, base)
                        }.getOrDefault("unavailable")
                        activity.runOnUiThread { result.success(state) }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun network(context: Context): String {
        val manager = context.getSystemService(ConnectivityManager::class.java)
        val caps = manager?.getNetworkCapabilities(manager.activeNetwork) ?: return "unknown"
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile"
            !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) -> "metered"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
            else -> "unknown"
        }
    }

    private fun safeOrigin(value: String): String {
        val uri = URI(value.trimEnd('/'))
        require(uri.scheme in setOf("http", "https") && !uri.host.isNullOrEmpty())
        require(uri.rawUserInfo == null && uri.rawQuery == null && uri.rawFragment == null)
        require(uri.rawPath.isNullOrEmpty())
        return uri.toASCIIString()
    }

    private fun <T> fetch(url: String, read: (InputStream) -> T): T {
        val connection = URI(url).toURL().openConnection() as HttpURLConnection
        connection.connectTimeout = 8_000
        connection.readTimeout = 25_000
        connection.instanceFollowRedirects = false
        connection.setRequestProperty("Accept-Encoding", "identity")
        try {
            require(connection.responseCode == 200)
            return connection.inputStream.use(read)
        } finally {
            connection.disconnect()
        }
    }

    private fun stage(context: Context, base: String): String {
        if (prompt != null) return "ready"
        if (sessionActive) return "installing"
        if (System.currentTimeMillis() < retryAfter) return "unavailable"
        val origin = safeOrigin(base)
        if (staged?.origin == origin && staged?.file?.isFile == true) return "ready"
        if (network(context) !in setOf("wifi", "ethernet")) return "waiting-network"
        val route = "$origin/api/releases/android"
        val envelope = fetch(route) { stream ->
            val data = ByteArray(8193)
            var total = 0
            while (total < data.size) {
                val count = stream.read(data, total, data.size - total)
                if (count < 0) break
                total += count
            }
            require(total in 1..8192)
            JSONObject(String(data, 0, total, Charsets.UTF_8))
        }
        val body = Base64.decode(envelope.getString("payload"), Base64.DEFAULT)
        val keyData = context.assets.open("cinevault-release-public.pem").bufferedReader().use {
            it.readText().replace("-----BEGIN PUBLIC KEY-----", "").replace("-----END PUBLIC KEY-----", "")
        }
        val key = KeyFactory.getInstance("RSA").generatePublic(X509EncodedKeySpec(Base64.decode(keyData, Base64.DEFAULT)))
        val verifier = Signature.getInstance("SHA256withRSA")
        verifier.initVerify(key)
        verifier.update(body)
        require(verifier.verify(Base64.decode(envelope.getString("signature"), Base64.DEFAULT)))
        val payload = JSONObject(String(body, Charsets.UTF_8))
        require(payload.getInt("schema") == 1 && payload.getString("channel") == "android")
        val build = payload.getLong("build")
        val name = payload.getString("version")
        val bytes = payload.getLong("bytes")
        val hash = payload.getString("sha256")
        val filename = payload.getString("filename")
        require(build in 1..2_100_000_000L && bytes in 1..LIMIT && digestPattern.matches(hash))
        require(versionPattern.matches(name) && filename == "CineVault-Android-$name-$build.apk")
        val installed = installed(context)
        if (build <= version(installed)) return "current"
        val directory = File(context.cacheDir, "network-release").apply { mkdirs() }
        val file = File(directory, filename)
        if (!file.isFile || !isVerified(file, bytes, hash)) {
            val part = File(directory, "release.part")
            try {
                fetch("$route/files/$filename") { input ->
                    part.outputStream().use { output ->
                        val buffer = ByteArray(64 * 1024)
                        var total = 0L
                        while (true) {
                            val received = input.read(buffer)
                            if (received < 0) break
                            total += received
                            require(total <= bytes)
                            output.write(buffer, 0, received)
                        }
                        require(total == bytes)
                    }
                }
                require(isVerified(part, bytes, hash))
                if (file.exists()) require(file.delete())
                require(part.renameTo(file))
            } finally {
                part.delete()
            }
        }
        val archive = archive(context, file)
        require(archive.packageName == context.packageName && version(archive) == build && archive.versionName == name)
        val signs = certificates(installed)
        require(signs.isNotEmpty() && signs == certificates(archive))
        directory.listFiles()?.filter { it.isFile && it != file }?.forEach { it.delete() }
        staged = Release(origin, build, file, bytes, hash)
        return "ready"
    }

    private fun isVerified(file: File, bytes: Long, hash: String): Boolean {
        if (file.length() != bytes) return false
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val count = input.read(buf)
                if (count < 0) break
                digest.update(buf, 0, count)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) } == hash
    }

    @Suppress("DEPRECATION")
    private val signingFlag: Int
        get() = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES

    @Suppress("DEPRECATION")
    private fun installed(context: Context) = context.packageManager.getPackageInfo(context.packageName, signingFlag)

    @Suppress("DEPRECATION")
    private fun archive(context: Context, file: File) = requireNotNull(
        context.packageManager.getPackageArchiveInfo(file.absolutePath, signingFlag))

    @Suppress("DEPRECATION")
    private fun version(info: PackageInfo) =
        if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun certificates(info: PackageInfo): Set<String> {
        val source = if (Build.VERSION.SDK_INT >= 28) info.signingInfo?.apkContentsSigners else info.signatures
        return source?.map { it.toCharsString() }?.toSet().orEmpty()
    }

    private fun apply(context: Context, base: String): String {
        if (sessionActive) return "installing"
        val release = staged?.takeIf { it.origin == safeOrigin(base) } ?: return "unavailable"
        if (release.build <= version(installed(context))) return "current"
        if (Build.VERSION.SDK_INT >= 26 && !context.packageManager.canRequestPackageInstalls()) return "permission"
        require(isVerified(release.file, release.bytes, release.hash))
        val installer = context.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(context.packageName)
        params.setSize(release.bytes)
        if (Build.VERSION.SDK_INT >= 31) params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        val sessionId = installer.createSession(params)
        try {
            installer.openSession(sessionId).use { session ->
                release.file.inputStream().use { input ->
                    session.openWrite("base.apk", 0, release.bytes).use { output ->
                        input.copyTo(output)
                        session.fsync(output)
                    }
                }
                val broadcast = Intent(context, NetworkReleaseReceiver::class.java)
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                val callback = PendingIntent.getBroadcast(context, sessionId, broadcast, flags)
                sessionActive = true
                session.commit(callback.intentSender)
            }
        } catch (error: Exception) {
            sessionActive = false
            installer.abandonSession(sessionId)
            throw error
        }
        return "installing"
    }

    @Suppress("DEPRECATION")
    fun status(intent: Intent) {
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            prompt = intent.getParcelableExtra(Intent.EXTRA_INTENT)
        } else {
            sessionActive = false
            if (status != PackageInstaller.STATUS_SUCCESS) {
                retryAfter = System.currentTimeMillis() + 15 * 60 * 1000
            }
        }
    }
}

class NetworkReleaseReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = NetworkRelease.status(intent)
}
