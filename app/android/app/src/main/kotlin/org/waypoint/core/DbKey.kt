package org.waypoint.core

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The 32-byte key that encrypts the local activity database.
 *
 * The key itself is random and stored only in wrapped (encrypted) form in app-private
 * storage. The wrapping key lives in the Android Keystore and never leaves it, so copying
 * the app's files off the phone does not reveal the database key.
 */
object DbKey {
    private const val ALIAS = "waypoint_db_wrap_v1"
    private const val FILE = "db.key.enc"
    private const val GCM_TAG_BITS = 128

    @Volatile
    private var cached: String? = null

    @Synchronized
    fun hex(context: Context): String {
        cached?.let { return it }
        val file = File(context.filesDir, FILE)
        val wrap = wrappingKey()
        val raw: ByteArray
        if (file.exists()) {
            val blob = file.readBytes()
            val ivLen = blob[0].toInt()
            val iv = blob.copyOfRange(1, 1 + ivLen)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, wrap, GCMParameterSpec(GCM_TAG_BITS, iv))
            raw = cipher.doFinal(blob, 1 + ivLen, blob.size - 1 - ivLen)
        } else {
            raw = ByteArray(32).also { SecureRandom().nextBytes(it) }
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, wrap)
            val ct = cipher.doFinal(raw)
            val tmp = File(context.filesDir, "$FILE.tmp")
            tmp.writeBytes(byteArrayOf(cipher.iv.size.toByte()) + cipher.iv + ct)
            if (!tmp.renameTo(file)) throw IllegalStateException("could not store database key")
        }
        val h = raw.joinToString("") { "%02x".format(it) }
        raw.fill(0)
        cached = h
        return h
    }

    private fun wrappingKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(
                ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return gen.generateKey()
    }
}
