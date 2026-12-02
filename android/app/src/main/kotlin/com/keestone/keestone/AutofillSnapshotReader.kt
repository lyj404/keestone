package com.keestone.keestone

import android.content.Context
import java.io.File
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import org.json.JSONObject

internal data class AutofillCredential(val uuid: String, val title: String, val username: String, val password: String) {
    val label: String
        get() = listOf(title, username).filter { it.isNotEmpty() }.joinToString(" — ").ifEmpty { "KeeStone" }
}

internal sealed interface AutofillSnapshotResult {
    data class Available(val matches: List<AutofillCredential>) : AutofillSnapshotResult
    data object Unavailable : AutofillSnapshotResult
}

internal object AutofillSnapshotReader {
    private const val SNAPSHOT_NAME = "keestone_autofill_snapshot.bin"
    private const val KEY_NAME = "keestone_autofill_snapshot.key"
    private val header = byteArrayOf('K'.code.toByte(), 'V'.code.toByte(), 'A'.code.toByte(), 'F'.code.toByte(), 1)
    private const val NONCE_BYTES = 12
    private const val TAG_BYTES = 16

    fun query(context: Context, packageId: String, domain: String?, phase: String): AutofillSnapshotResult {
        fun unavailable(state: String): AutofillSnapshotResult {
            AutofillDiagnostics.record(context, "snapshot phase=$phase state=$state matched=0")
            return AutofillSnapshotResult.Unavailable
        }
        val snapshot = File(context.filesDir, SNAPSHOT_NAME)
        val keyFile = File(context.filesDir, KEY_NAME)
        if (!snapshot.exists()) return unavailable("missing")
        if (!keyFile.exists()) return unavailable("key-missing")
        return try {
            val bytes = snapshot.readBytes()
            if (bytes.size < header.size + NONCE_BYTES + TAG_BYTES || !bytes.copyOf(header.size).contentEquals(header)) {
                return unavailable("invalid-header")
            }
            if (keyFile.length() != 32L) return unavailable("invalid-key")
            val key = keyFile.readBytes()
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, bytes, header.size, NONCE_BYTES))
            val offset = header.size + NONCE_BYTES
            val clear = cipher.doFinal(bytes, offset, bytes.size - offset)
            val matches = match(JSONObject(String(clear, Charsets.UTF_8)), packageId, domain)
                ?: return unavailable("invalid-entries")
            AutofillDiagnostics.record(context, "snapshot phase=$phase state=readable matched=${matches.size}")
            AutofillSnapshotResult.Available(matches)
        } catch (_: Exception) {
            unavailable("read-failed")
        }
    }

    internal fun match(snapshot: JSONObject, packageId: String, domain: String?): List<AutofillCredential>? {
        if (snapshot.optInt("version") != 1) return null
        val entries = snapshot.optJSONArray("entries") ?: return null
        return (0 until entries.length()).mapNotNull { index ->
            val entry = entries.optJSONObject(index) ?: return@mapNotNull null
            val tokens = entry.optJSONArray(if (domain == null) "packageIds" else "domains") ?: return@mapNotNull null
            val matches = (0 until tokens.length()).any {
                matchesAutofillTarget(tokens.optString(it), packageId, domain)
            }
            if (!matches) return@mapNotNull null
            val uuid = entry.optString("uuid").takeIf { it.isNotEmpty() } ?: return@mapNotNull null
            AutofillCredential(uuid, entry.optString("title"), entry.optString("username"), entry.optString("password"))
        }
    }
}
