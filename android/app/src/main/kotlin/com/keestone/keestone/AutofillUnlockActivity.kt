package com.keestone.keestone

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.autofill.AutofillManager
import android.view.inputmethod.InlineSuggestionsRequest
import androidx.annotation.RequiresApi
import java.util.UUID

// Owns the framework result in the calling task while the ordinary KeeStone task opens the vault.
@RequiresApi(Build.VERSION_CODES.O)
class AutofillUnlockActivity : Activity() {
    private val handler = Handler(Looper.getMainLooper())
    private var token: String? = null
    private var leftForVault = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val target = intent.getBundleExtra(AUTOFILL_TARGET)?.let(AutofillTarget::fromBundle)
        if (target == null || savedInstanceState != null) {
            finish()
            return
        }
        val request = UUID.randomUUID().toString()
        token = request
        if (intent.getBooleanExtra(AUTOFILL_MANUAL, false)) {
            val label = if (target.domain != null && target.webTrust == AutofillWebTrustResult.VERIFIED_APP) {
                "${target.domain} (${target.packageName})"
            } else target.domain ?: target.packageName
            val associationPackage = autofillAssociationPackage(
                target.packageName, target.domain, target.webTrust == AutofillWebTrustResult.TRUSTED_BROWSER,
            )
            val selection = AutofillSelection(
                label, target.usernameIds.isNotEmpty(), target.passwordIds.isNotEmpty(), associationPackage,
            )
            AutofillUnlockRequests.registerSelection(request, selection) { uuid ->
                if (uuid == null) finish() else authenticateSelection(target, uuid)
            }
        } else {
            AutofillUnlockRequests.register(request) { ready -> complete(target, ready) }
        }
        handler.postDelayed({ AutofillUnlockRequests.complete(request, false) }, 5 * 60 * 1000L)
        try {
            startActivity(Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                putExtra(AUTOFILL_UNLOCK_REQUEST, request)
            })
        } catch (_: ActivityNotFoundException) {
            AutofillUnlockRequests.complete(request, false)
        }
    }

    override fun onStop() {
        super.onStop()
        leftForVault = true
    }

    override fun onResume() {
        super.onResume()
        if (leftForVault) token?.let { AutofillUnlockRequests.complete(it, false) }
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        token?.let(AutofillUnlockRequests::remove)
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    private fun authenticateSelection(target: AutofillTarget, uuid: String) {
        startActivityForResult(Intent(this, AutofillAuthActivity::class.java)
            .putExtra(AUTOFILL_TARGET, target.toBundle())
            .putExtra(AUTOFILL_ENTRY, uuid)
            .putExtra(AUTOFILL_MANUAL, true), VERIFY_SELECTION)
    }

    @Deprecated("Receives the Dataset from the credential authentication activity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == VERIFY_SELECTION) {
            setResult(resultCode, data)
            finish()
        }
    }

    @Suppress("DEPRECATION")
    private fun complete(target: AutofillTarget, ready: Boolean) {
        val snapshot = if (ready) AutofillSnapshotReader.query(this, target, "unlock") else null
        val inline = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            intent.getParcelableExtra<InlineSuggestionsRequest>(AUTOFILL_INLINE)
        } else null
        val response = (snapshot as? AutofillSnapshotResult.Available)?.let { autofillResponse(this, target, it.matches, inline) }
        if (response != null) {
            setResult(RESULT_OK, Intent().putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, response))
            AutofillDiagnostics.record(this, "unlock result=returned", target.requestId)
        } else {
            setResult(RESULT_CANCELED)
            AutofillDiagnostics.record(this, "unlock result=cancelled", target.requestId)
        }
        finish()
    }
    private companion object {
        const val VERIFY_SELECTION = 1
    }
}

internal const val AUTOFILL_UNLOCK_REQUEST = "autofillUnlockRequest"
