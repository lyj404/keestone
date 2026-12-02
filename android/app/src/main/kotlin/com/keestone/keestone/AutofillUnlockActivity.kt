package com.keestone.keestone

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.autofill.AutofillManager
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
        AutofillUnlockRequests.register(request) { ready -> complete(target, ready) }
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

    private fun complete(target: AutofillTarget, ready: Boolean) {
        val snapshot = if (ready) AutofillSnapshotReader.query(this, target.packageName, target.domain, "unlock") else null
        val response = (snapshot as? AutofillSnapshotResult.Available)?.let { autofillResponse(this, target, it.matches) }
        if (response != null) {
            setResult(RESULT_OK, Intent().putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, response))
            AutofillDiagnostics.record(this, "unlock result=returned")
        } else {
            setResult(RESULT_CANCELED)
            AutofillDiagnostics.record(this, "unlock result=cancelled")
        }
        finish()
    }
}

internal const val AUTOFILL_UNLOCK_REQUEST = "autofillUnlockRequest"

// Accessed from the Android main thread. Only the private authentication activity can register a token.
internal object AutofillUnlockRequests {
    private val requests = mutableMapOf<String, (Boolean) -> Unit>()

    fun register(token: String, callback: (Boolean) -> Unit) {
        requests[token] = callback
    }

    fun contains(token: String?) = token != null && requests.containsKey(token)

    fun complete(token: String, ready: Boolean): Boolean {
        val callback = requests.remove(token) ?: return false
        callback(ready)
        return true
    }

    fun remove(token: String) { requests.remove(token) }
}
