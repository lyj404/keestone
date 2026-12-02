package com.keestone.keestone

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.CancellationSignal
import android.util.Base64
import org.json.JSONArray
import org.json.JSONException
import java.io.IOException
import java.net.SocketTimeoutException
import java.net.URL
import java.security.MessageDigest
import javax.net.ssl.HttpsURLConnection

internal object AutofillWebTrust {
    private const val LOGIN_RELATION = "delegate_permission/common.get_login_creds"
    private const val MAX_STATEMENT_BYTES = 128 * 1024
    private const val NETWORK_TIMEOUT_MS = 1000

    // Published in Microsoft's MSAL Android browser safelist (SHA-512).
    private const val CHROME = "7fmduHKTdHHrlMvldlEqAIlSfii1tl35bxj1OXN5Ve8c4lU6URVu4xtSHc3BVZxS6WWJnxMDhIfQN0N0K2NDJg=="
    // Published by Mozilla at accounts.firefox.com/.well-known/assetlinks.json.
    private const val FIREFOX = "A78B62A5165B4494B2FEAD9E76A280D22D937FEE6251AECE599446B2EA319B04"

    fun verify(context: Context, packageName: String, host: String, signal: CancellationSignal, requestId: String?): AutofillWebTrustResult {
        fun unverified(reason: String): AutofillWebTrustResult {
            AutofillDiagnostics.record(context, "web-verification result=unverified reason=$reason", requestId)
            return AutofillWebTrustResult.UNVERIFIED
        }
        return try {
            val certificates = signingCertificates(context.packageManager, packageName)
            if (signal.isCanceled) return unverified("cancelled")
            if (certificates.isEmpty()) return unverified("no-signing-certificates")
            val trustedBrowser = when (packageName) {
                "com.android.chrome" -> certificates.all {
                    Base64.encodeToString(MessageDigest.getInstance("SHA-512").digest(it), Base64.NO_WRAP) == CHROME
                }
                "org.mozilla.firefox" -> certificates.all { sha256(it) == FIREFOX }
                else -> null
            }
            if (trustedBrowser != null) {
                return if (trustedBrowser) AutofillWebTrustResult.TRUSTED_BROWSER else unverified("browser-signature")
            }
            val fingerprints = certificates.map(::sha256).toSet()
            val connection = URL("https", host, "/.well-known/assetlinks.json").openConnection() as HttpsURLConnection
            connection.connectTimeout = NETWORK_TIMEOUT_MS
            connection.readTimeout = NETWORK_TIMEOUT_MS
            connection.instanceFollowRedirects = false
            try {
                val status = connection.responseCode
                if (signal.isCanceled) return unverified("cancelled")
                if (status != 200) return unverified("asset-links-http status=$status")
                val bytes = connection.inputStream.use { stream ->
                    val body = java.io.ByteArrayOutputStream()
                    val buffer = ByteArray(4096)
                    while (!signal.isCanceled) {
                        val read = stream.read(buffer)
                        if (read < 0) break
                        if (body.size() + read > MAX_STATEMENT_BYTES) return unverified("asset-links-too-large")
                        body.write(buffer, 0, read)
                    }
                    body.toByteArray()
                }
                if (signal.isCanceled) return unverified("cancelled")
                if (permitsLoginSharing(JSONArray(String(bytes, Charsets.UTF_8)), packageName, fingerprints)) {
                    AutofillWebTrustResult.VERIFIED_APP
                } else unverified("asset-links-no-login-delegation")
            } finally {
                connection.disconnect()
            }
        } catch (_: PackageManager.NameNotFoundException) {
            unverified("package-unavailable")
        } catch (_: SocketTimeoutException) {
            unverified("asset-links-timeout")
        } catch (_: IOException) {
            unverified("asset-links-network")
        } catch (_: JSONException) {
            unverified("asset-links-invalid-json")
        } catch (_: Exception) {
            unverified("verification-error")
        }
    }

    internal fun permitsLoginSharing(statements: JSONArray, packageName: String, fingerprints: Set<String>): Boolean {
        if (fingerprints.isEmpty()) return false
        val authorized = mutableSetOf<String>()
        for (i in 0 until statements.length()) {
            val statement = statements.optJSONObject(i) ?: continue
            val relations = statement.optJSONArray("relation") ?: continue
            if ((0 until relations.length()).none { relations.optString(it) == LOGIN_RELATION }) continue
            val target = statement.optJSONObject("target") ?: continue
            if (target.optString("namespace") != "android_app" || target.optString("package_name") != packageName) continue
            val signatures = target.optJSONArray("sha256_cert_fingerprints") ?: continue
            for (j in 0 until signatures.length()) {
                authorized.add(signatures.optString(j).replace(":", "").uppercase())
            }
        }
        return authorized.containsAll(fingerprints)
    }

    fun packageFingerprints(context: Context, packageName: String): Set<String> = try {
        signingCertificates(context.packageManager, packageName).map(::sha256).toSet()
    } catch (_: Exception) {
        emptySet()
    }

    @Suppress("DEPRECATION")
    private fun signingCertificates(manager: PackageManager, packageName: String): List<ByteArray> {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            manager.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
                .signingInfo?.apkContentsSigners
        } else {
            manager.getPackageInfo(packageName, PackageManager.GET_SIGNATURES).signatures
        }
        return signatures.orEmpty().map { it.toByteArray() }
    }

    private fun sha256(certificate: ByteArray): String = MessageDigest.getInstance("SHA-256")
        .digest(certificate).joinToString("") { "%02X".format(it) }
}
