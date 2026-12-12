package ru.dimsotis.mailwing

import android.app.Activity
import android.app.ActivityManager
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    private val channel = "ru.dimsotis.mailwing/platform"
    private val reqPickAttachment = 5109
    private val reqSaveAttachment = 5110
    private val keyAlias = "mailwing_vault_aes_v1"

    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingSaveResult: MethodChannel.Result? = null
    private var pendingSaveSourcePath: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        applyTaskDescriptionIcon()
    }

    override fun onResume() {
        super.onResume()
        applyTaskDescriptionIcon()
    }

    override fun setTaskDescription(taskDescription: ActivityManager.TaskDescription?) {
        super.setTaskDescription(buildTaskDescriptionWithIcon(taskDescription))
    }

    private fun applyTaskDescriptionIcon() {
        try {
            super.setTaskDescription(buildTaskDescriptionWithIcon(null))
        } catch (_: Exception) {
            // Never fail launch on vendor ROM TaskDescription quirks
        }
    }

    private fun buildTaskDescriptionWithIcon(
        base: ActivityManager.TaskDescription?
    ): ActivityManager.TaskDescription {
        val label = base?.label?.takeIf { it.isNotBlank() }?.toString() ?: "MailWing"
        @Suppress("DEPRECATION")
        val primaryColor = base?.primaryColor ?: 0
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val builder = ActivityManager.TaskDescription.Builder()
                .setLabel(label)
                .setIcon(R.drawable.ic_recents_icon)
            if (primaryColor != 0) {
                builder.setPrimaryColor(primaryColor)
            }
            builder.build()
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            @Suppress("DEPRECATION")
            if (primaryColor != 0) {
                ActivityManager.TaskDescription(label, R.drawable.ic_recents_icon, primaryColor)
            } else {
                ActivityManager.TaskDescription(label, R.drawable.ic_recents_icon)
            }
        } else {
            val bmp = BitmapFactory.decodeResource(resources, R.drawable.ic_recents_icon)
            @Suppress("DEPRECATION")
            if (primaryColor != 0) {
                ActivityManager.TaskDescription(label, bmp, primaryColor)
            } else {
                ActivityManager.TaskDescription(label, bmp)
            }
        }
    }

    override fun onDestroy() {
        ioExecutor.shutdownNow()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getFilesDir" -> result.success(filesDir.absolutePath)
                    "openUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        if (url.startsWith("https://") || url.startsWith("http://") || url.startsWith("mailto:")) {
                            try {
                                val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
                                startActivity(intent)
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        } else {
                            result.success(false)
                        }
                    }
                    "protectSecret" -> {
                        val plain = call.argument<String>("value") ?: ""
                        try {
                            result.success(encryptSecret(plain))
                        } catch (e: Exception) {
                            result.error("KEYSTORE_ERROR", e.message, null)
                        }
                    }
                    "unprotectSecret" -> {
                        val token = call.argument<String>("value") ?: ""
                        try {
                            result.success(decryptSecret(token))
                        } catch (e: Exception) {
                            result.error("KEYSTORE_ERROR", e.message, null)
                        }
                    }
                    "pickAttachment" -> {
                        pendingPickResult?.success(null)
                        pendingPickResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                        }
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, reqPickAttachment)
                        } catch (_: Exception) {
                            pendingPickResult = null
                            result.success(null)
                        }
                    }
                    "saveAttachment" -> {
                        val suggested = call.argument<String>("suggestedName") ?: "attachment.bin"
                        val sourcePath = call.argument<String>("sourcePath")
                        val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                        if (sourcePath.isNullOrBlank() || !File(sourcePath).exists()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        pendingSaveResult?.success(null)
                        pendingSaveResult = result
                        pendingSaveSourcePath = sourcePath
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = mimeType
                            putExtra(Intent.EXTRA_TITLE, suggested)
                        }
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, reqSaveAttachment)
                        } catch (_: Exception) {
                            pendingSaveResult = null
                            pendingSaveSourcePath = null
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun getOrCreateKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = ks.getKey(keyAlias, null) as? SecretKey
        if (existing != null) return existing

        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(
            keyAlias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        gen.init(spec)
        return gen.generateKey()
    }

    private fun encryptSecret(plaintext: String): String {
        if (plaintext.isEmpty()) return ""
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        val iv = cipher.iv
        val ct = cipher.doFinal(plaintext.toByteArray(StandardCharsets.UTF_8))
        val combined = ByteArray(iv.size + ct.size)
        System.arraycopy(iv, 0, combined, 0, iv.size)
        System.arraycopy(ct, 0, combined, iv.size, ct.size)
        return "aks:" + Base64.encodeToString(combined, Base64.NO_WRAP)
    }

    private fun decryptSecret(token: String): String {
        if (token.isEmpty()) return ""
        if (!token.startsWith("aks:")) return ""
        val combined = Base64.decode(token.removePrefix("aks:"), Base64.NO_WRAP)
        if (combined.size <= 12) return ""
        val iv = combined.copyOfRange(0, 12)
        val ct = combined.copyOfRange(12, combined.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), GCMParameterSpec(128, iv))
        val plain = cipher.doFinal(ct)
        return String(plain, StandardCharsets.UTF_8)
    }

    private fun queryDisplayName(uri: Uri): String {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) {
                val name = c.getString(0)
                if (!name.isNullOrBlank()) return name
            }
        }
        return "attachment_${System.currentTimeMillis()}"
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)

        if (requestCode == reqPickAttachment) {
            val cb = pendingPickResult
            pendingPickResult = null
            if (cb == null) return
            val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri == null) {
                cb.success(null)
                return
            }
            ioExecutor.execute {
                val copiedPath = try {
                    val safeName = queryDisplayName(uri)
                        .replace(Regex("[^A-Za-z0-9._\\-А-Яа-яЁё ]"), "_")
                    val dir = File(filesDir, "attachments").apply { mkdirs() }
                    val dest = File(dir, "${System.currentTimeMillis()}_$safeName")
                    val input = contentResolver.openInputStream(uri)
                    if (input == null) {
                        null
                    } else {
                        input.use { src ->
                            dest.outputStream().use { out -> src.copyTo(out) }
                        }
                        if (dest.exists() && dest.length() > 0) dest.absolutePath else null
                    }
                } catch (_: Exception) {
                    null
                }
                mainHandler.post { cb.success(copiedPath) }
            }
        } else if (requestCode == reqSaveAttachment) {
            val cb = pendingSaveResult
            val srcPath = pendingSaveSourcePath
            pendingSaveResult = null
            pendingSaveSourcePath = null
            if (cb == null) return
            val destUri = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (destUri == null || srcPath.isNullOrBlank()) {
                cb.success(null)
                return
            }
            ioExecutor.execute {
                val savedUri = try {
                    val srcFile = File(srcPath)
                    val out = contentResolver.openOutputStream(destUri)
                    if (!srcFile.exists() || out == null) {
                        null
                    } else {
                        out.use { dst ->
                            srcFile.inputStream().use { src -> src.copyTo(dst) }
                        }
                        destUri.toString()
                    }
                } catch (_: Exception) {
                    null
                }
                mainHandler.post { cb.success(savedUri) }
            }
        }
    }
}
