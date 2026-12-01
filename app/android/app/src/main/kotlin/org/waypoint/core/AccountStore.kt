package org.waypoint.core

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The signed-in session (token, account id, name), kept as one small encrypted file.
 *
 * Same approach as [DbKey]: the file holds only ciphertext, and the key that encrypts it lives
 * in the Android Keystore and never leaves it, so copying the app's files off the phone does not
 * reveal the session token or the account's master key, which is kept in a second file so syncing
 * works after a restart. The master key goes from the Rust core to here and never to the UI.
 */
object AccountStore {
    private const val ALIAS = "waypoint_account_wrap_v1"
    private const val FILE = "account.session.enc"
    private const val MASTER_FILE = "account.master.enc"
    private const val GCM_TAG_BITS = 128

    fun load(context: Context): String? = read(context, FILE)
    fun save(context: Context, json: String) = write(context, FILE, json)

    /** The account master key as hex, kept so syncing works after a restart. */
    fun loadMaster(context: Context): String? = read(context, MASTER_FILE)
    fun saveMaster(context: Context, hex: String) = write(context, MASTER_FILE, hex)

    @Synchronized
    private fun read(context: Context, name: String): String? {
        val file = File(context.filesDir, name)
        if (!file.exists()) return null
        val blob = file.readBytes()
        val ivLen = blob[0].toInt()
        val iv = blob.copyOfRange(1, 1 + ivLen)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, wrappingKey(), GCMParameterSpec(GCM_TAG_BITS, iv))
        return String(cipher.doFinal(blob, 1 + ivLen, blob.size - 1 - ivLen), Charsets.UTF_8)
    }

    @Synchronized
    private fun write(context: Context, name: String, value: String) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, wrappingKey())
        val ct = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val tmp = File(context.filesDir, "$name.tmp")
        tmp.writeBytes(byteArrayOf(cipher.iv.size.toByte()) + cipher.iv + ct)
        if (!tmp.renameTo(File(context.filesDir, name))) {
            throw IllegalStateException("could not store the sign-in")
        }
    }

    @Synchronized
    fun clear(context: Context) {
        for (name in listOf(FILE, MASTER_FILE)) {
            val file = File(context.filesDir, name)
            if (file.exists() && !file.delete()) throw IllegalStateException("could not remove the sign-in")
        }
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
