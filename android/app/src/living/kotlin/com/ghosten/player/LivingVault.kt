package com.ghosten.player

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal class LivingVault(context: Context, messenger: BinaryMessenger) {
    private val prefs = context.getSharedPreferences("living_private", Context.MODE_PRIVATE)
    private val channel = MethodChannel(messenger, "living/vault",
        io.flutter.plugin.common.StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
    private val key get() = LivingCrypto.key

    init { channel.setMethodCallHandler(::handle) }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        try {
            val name = requireNotNull(if (call.method == "write") call.argument<String>("key") else call.arguments as? String)
            require(name.matches(Regex("[a-zA-Z0-9_.-]{1,96}")))
            if (call.method == "contains") return result.success(prefs.contains(name))
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            when(call.method) {
                "read" -> {
                    val stored = prefs.getString(name,null) ?: return result.success(null)
                    val data = Base64.decode(stored,Base64.NO_WRAP)
                    require(data.size >= 28)
                    cipher.init(Cipher.DECRYPT_MODE,key,GCMParameterSpec(128,data,0,12))
                    cipher.updateAAD(name.toByteArray())
                    result.success(String(cipher.doFinal(data,12,data.size-12),Charsets.UTF_8))
                }
                "write" -> {
                    val bytes = requireNotNull(call.argument<String>("value")).toByteArray()
                    require(bytes.size <= 3*1024*1024)
                    cipher.init(Cipher.ENCRYPT_MODE,key)
                    cipher.updateAAD(name.toByteArray())
                    check(cipher.iv.size == 12)
                    val value = Base64.encodeToString(cipher.iv + cipher.doFinal(bytes),Base64.NO_WRAP)
                    check(prefs.edit().putString(name,value).commit())
                    result.success(null)
                }
                "delete" -> {
                    check(prefs.edit().remove(name).commit())
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            result.error("vault", "无法读取或保存电视上的加密数据", null)
        }
    }

    fun close() = channel.setMethodCallHandler(null)
}

internal object LivingCrypto {
    val key: SecretKey by lazy {
        val alias = "living.private.v1"
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey) ?: KeyGenerator.getInstance("AES","AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(alias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
            generateKey()
        }
    }

    fun encrypt(id: String, raw: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE,key)
        cipher.updateAAD(id.toByteArray())
        check(cipher.iv.size == 12)
        return cipher.iv + cipher.doFinal(raw)
    }

    fun decrypt(id: String, raw: ByteArray): ByteArray {
        require(raw.size >= 28)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE,key,GCMParameterSpec(128,raw,0,12))
        cipher.updateAAD(id.toByteArray())
        return cipher.doFinal(raw,12,raw.size-12)
    }
}
