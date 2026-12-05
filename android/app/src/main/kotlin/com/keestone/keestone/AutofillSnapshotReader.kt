package com.keestone.keestone

import android.content.Context
import android.os.Build
import androidx.annotation.RequiresApi
import java.io.File
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import org.json.JSONObject

internal data class AutofillCredential(val uuid: String, val title: String, val username: String, val password: String) {
    val label: String
        get() = listOf(title, username).filter { it.isNotEmpty() }.joinToString(" — ").ifEmpty { "KeeStone" }

    @RequiresApi(Build.VERSION_CODES.O)
    fun canFill(target: AutofillTarget): Boolean =
        (target.usernameIds.isNotEmpty() && username.isNotEmpty()) ||
            (target.passwordIds.isNotEmpty() && password.isNotEmpty())

    @RequiresApi(Build.VERSION_CODES.O)
    fun canFillFocus(target: AutofillTarget): Boolean =
        target.focus?.canFill(username, password) ?: canFill(target)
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

    @RequiresApi(Build.VERSION_CODES.O)
    fun query(context: Context, target: AutofillTarget, phase: String, selectedUuid: String? = null): AutofillSnapshotResult {
        fun diagnostic(message: String) = AutofillDiagnostics.record(context, "snapshot phase=$phase $message", target.requestId)
        fun unavailable(state: String): AutofillSnapshotResult {
            diagnostic("state=$state matched=0")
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
            val fingerprints = lazy { AutofillWebTrust.packageFingerprints(context, target.packageName) }
            val matches = match(JSONObject(String(clear, Charsets.UTF_8)), target, selectedUuid, fingerprints, ::diagnostic)
                ?: return unavailable("invalid-entries")
            AutofillSnapshotResult.Available(matches)
        } catch (_: Exception) {
            unavailable("read-failed")
        }
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun match(
        snapshot: JSONObject, target: AutofillTarget, selectedUuid: String?, fingerprints: Lazy<Set<String>>,
        diagnostic: (String) -> Unit,
    ): List<AutofillCredential>? {
        if (snapshot.optInt("version") != 1) return null
        val entries = snapshot.optJSONArray("entries") ?: return null
        var packageChecked = false
        var packageAssociations = 0
        var signaturePassed = 0
        var signatureRejected = 0
        val credentials = selectAutofillMatches<AutofillCredential>(
            target.domain, target.webTrust, canFillFocus = { it.canFillFocus(target) },
        ) { domain ->
            packageChecked = packageChecked || (domain == null && selectedUuid == null)
            (0 until entries.length()).mapNotNull { index ->
                val entry = entries.optJSONObject(index) ?: return@mapNotNull null
                val uuid = entry.optString("uuid").takeIf { it.isNotEmpty() } ?: return@mapNotNull null
                if (selectedUuid != null) {
                    if (uuid != selectedUuid) return@mapNotNull null
                } else {
                    val signatures = if (domain == null) entry.optJSONObject("packageSignatures") else null
                    val matches = if (signatures?.has(target.packageName) == true) {
                        packageAssociations++
                        val allowed = signatures.optJSONArray(target.packageName)?.let { stored ->
                            (0 until stored.length()).map { stored.optString(it) }.toSet()
                        }.orEmpty()
                        val permitted = allowed.isNotEmpty() && permitsAutofillSigners(allowed, fingerprints.value)
                        if (permitted) signaturePassed++ else signatureRejected++
                        permitted
                    } else {
                        val tokens = entry.optJSONArray(if (domain == null) "packageIds" else "domains") ?: return@mapNotNull null
                        val matched = (0 until tokens.length()).any {
                            matchesAutofillTarget(tokens.optString(it), target.packageName, domain)
                        }
                        if (matched && domain == null) packageAssociations++
                        matched
                    }
                    if (!matches) return@mapNotNull null
                }
                AutofillCredential(uuid, entry.optString("title"), entry.optString("username"), entry.optString("password"))
                    .takeIf { it.canFill(target) }
            }
        }
        diagnostic("state=readable matched=${credentials.size} createdAtMs=${snapshot.optLong("createdAt")} " +
            "packageChecked=$packageChecked packageAssociations=$packageAssociations " +
            "signaturePassed=$signaturePassed signatureRejected=$signatureRejected " +
            "focusedMatches=${credentials.count { it.canFillFocus(target) }}")
        return credentials
    }
}
