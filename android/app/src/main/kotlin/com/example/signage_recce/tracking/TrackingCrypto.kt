package com.example.signage_recce.tracking

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Seals one queue line (coordinates) for storage on the phone. */
interface LineCipher {
    fun seal(plain: String): String
    fun open(sealed: String): String
}

/**
 * Phase 4: GPS lines at rest are encrypted (AES-256-GCM, key kept in the Android Keystore, never exported, never in a file).
 * Stored form: `e1|<eventId>|<base64 iv+ciphertext>`. The event id stays readable on purpose (a random id, no location): removing
 * acknowledged lines never needs a decrypt. Plain JSON lines written before this phase stay readable as they are (nothing is
 * rewritten or deleted). Without a usable Keystore (or in JVM tests) [cipher] is null and lines are written as plain JSON, as before.
 */
object TrackingCrypto {
    const val PREFIX = "e1|"
    @Volatile var cipher: LineCipher? = null
    @Volatile private var tried = false

    /** Installs the Keystore cipher once (called by the context-based queue APIs; JVM tests use the dir-based ones and stay plain). */
    fun ensure() {
        if (tried) return
        synchronized(this) {
            if (tried) return
            tried = true
            if (cipher == null) cipher = KeystoreLineCipher.createOrNull()
        }
    }

    /** For tests: install a cipher (or none) explicitly. */
    fun installForTests(c: LineCipher?) { cipher = c; tried = true }

    fun seal(line: String): String {
        val c = cipher ?: return line
        return try {
            val id = try { JSONObject(line).optString("eventId") } catch (_: Exception) { "" }
            if (id.contains('|') || id.contains('\n')) return line // never happens for generated ids; kept readable rather than ambiguous
            PREFIX + id + "|" + c.seal(line)
        } catch (_: Exception) { line } // a seal failure never loses the record: it is stored as before
    }

    /** Plain JSON for a line in either form; null when a sealed line cannot be opened (other key / damaged). */
    fun open(line: String): String? {
        if (!line.startsWith(PREFIX)) return line
        val c = cipher ?: return null
        val cut = line.lastIndexOf('|')
        if (cut < PREFIX.length) return null
        return try { c.open(line.substring(cut + 1)) } catch (_: Exception) { null }
    }

    /** Event id of a line in either form, without decrypting. */
    fun idOf(line: String): String? {
        if (line.startsWith(PREFIX)) {
            val cut = line.lastIndexOf('|')
            return if (cut > PREFIX.length) line.substring(PREFIX.length, cut).ifEmpty { null } else null
        }
        return try { JSONObject(line).optString("eventId").ifEmpty { null } } catch (_: Exception) { null }
    }
}

private class KeystoreLineCipher(private val key: SecretKey) : LineCipher {
    override fun seal(plain: String): String {
        val c = Cipher.getInstance(TRANSFORM)
        c.init(Cipher.ENCRYPT_MODE, key) // the Keystore picks a fresh random IV for every line
        val iv = c.iv
        val ct = c.doFinal(plain.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(iv + ct, Base64.NO_WRAP)
    }

    override fun open(sealed: String): String {
        val all = Base64.decode(sealed, Base64.NO_WRAP)
        val c = Cipher.getInstance(TRANSFORM)
        c.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, all, 0, IV_LEN))
        return String(c.doFinal(all, IV_LEN, all.size - IV_LEN), Charsets.UTF_8)
    }

    companion object {
        private const val ALIAS = "adinn_tracking_queue_v1"
        private const val TRANSFORM = "AES/GCM/NoPadding"
        private const val IV_LEN = 12

        fun createOrNull(): LineCipher? {
            if (Build.VERSION.SDK_INT < 23) return null
            return try {
                val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
                val key = (ks.getEntry(ALIAS, null) as? KeyStore.SecretKeyEntry)?.secretKey ?: KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
                    init(
                        KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                            .setKeySize(256)
                            .build(),
                    )
                    generateKey()
                }
                KeystoreLineCipher(key).also { it.open(it.seal("{}")) } // self-check: a broken Keystore falls back to plain lines
            } catch (_: Exception) { null }
        }
    }
}
