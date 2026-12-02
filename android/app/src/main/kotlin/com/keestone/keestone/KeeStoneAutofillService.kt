package com.keestone.keestone

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.service.autofill.AutofillService
import android.service.autofill.Dataset
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.Presentations
import android.service.autofill.SaveCallback
import android.service.autofill.SaveRequest
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import java.util.concurrent.Executors

@RequiresApi(Build.VERSION_CODES.O)
class KeeStoneAutofillService : AutofillService() {
    private val worker = Executors.newFixedThreadPool(2)
    private val main = Handler(Looper.getMainLooper())

    override fun onFillRequest(request: FillRequest, cancellationSignal: CancellationSignal, callback: FillCallback) {
        AutofillDiagnostics.record(this, "request received contexts=${request.fillContexts.size}")
        val context = request.fillContexts.lastOrNull()
        if (context == null) {
            callback.onSuccess(null)
            return
        }
        val timeout = Runnable {
            if (!cancellationSignal.isCanceled) callback.onSuccess(null)
            cancellationSignal.cancel()
        }
        main.postDelayed(timeout, 3500)
        worker.execute {
            if (cancellationSignal.isCanceled) return@execute
            val response = try {
                val target = AutofillTargetParser.parse(context)
                if (target == null) {
                    AutofillDiagnostics.record(this, "response=none reason=no-target")
                    null
                } else responseFor(target, cancellationSignal)
            } catch (_: RuntimeException) {
                AutofillDiagnostics.record(this, "response=none reason=request-failed")
                null
            }
            main.post {
                main.removeCallbacks(timeout)
                if (!cancellationSignal.isCanceled) callback.onSuccess(response)
            }
        }
    }

    override fun onDestroy() {
        worker.shutdownNow()
        main.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) = callback.onSuccess()

    private fun responseFor(target: AutofillTarget, signal: CancellationSignal): FillResponse? {
        AutofillDiagnostics.record(this, "fields username=${target.usernameIds.size} " +
            "password=${target.passwordIds.size} hasDomain=${target.domain != null}")
        val snapshot = AutofillSnapshotReader.query(this, target.packageName, target.domain, "request")
        if (snapshot is AutofillSnapshotResult.Available && snapshot.matches.isEmpty()) {
            AutofillDiagnostics.record(this, "response=none reason=no-candidates")
            return null
        }
        if (target.domain != null && !AutofillWebTrust.verify(this, target.packageName, target.domain, signal)) {
            AutofillDiagnostics.record(this, "response=none reason=unverified-web-target")
            return null
        }
        if (signal.isCanceled) return null
        return when (snapshot) {
            is AutofillSnapshotResult.Available -> autofillResponse(this, target, snapshot.matches)
            AutofillSnapshotResult.Unavailable -> unlockResponse(target)
        }
    }

    private fun unlockResponse(target: AutofillTarget): FillResponse {
        val intent = Intent(this, AutofillUnlockActivity::class.java).putExtra(AUTOFILL_TARGET, target.toBundle())
        val menu = autofillPresentation(this, getString(R.string.autofill_unlock_vault))
        val builder = FillResponse.Builder()
        val ids = target.ids.toTypedArray()
        val sender = autofillPendingIntent(this, intent).intentSender
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            builder.setAuthentication(ids, sender, Presentations.Builder().setMenuPresentation(menu).build())
        } else {
            @Suppress("DEPRECATION")
            builder.setAuthentication(ids, sender, menu)
        }
        AutofillDiagnostics.record(this, "response=unlock-vault")
        return builder.build()
    }
}

internal const val AUTOFILL_TARGET = "autofillTarget"
internal const val AUTOFILL_ENTRY = "autofillEntry"

internal fun autofillPendingIntent(context: Context, intent: Intent): PendingIntent {
    intent.data = Uri.fromParts("keestone-autofill", newAutofillRequestIdentity(), null)
    val mutable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
    return PendingIntent.getActivity(context, 0, intent, mutable)
}

internal fun autofillPresentation(context: Context, label: String) =
    RemoteViews(context.packageName, android.R.layout.simple_list_item_1).apply {
        setTextViewText(android.R.id.text1, label)
    }

@RequiresApi(Build.VERSION_CODES.O)
@Suppress("DEPRECATION")
internal fun autofillResponse(context: Context, target: AutofillTarget, matches: List<AutofillCredential>): FillResponse? {
    val candidates = matches.filter { credential ->
        (target.usernameIds.isNotEmpty() && credential.username.isNotEmpty()) ||
            (target.passwordIds.isNotEmpty() && credential.password.isNotEmpty())
    }.take(10)
    AutofillDiagnostics.record(context, "response=${if (candidates.isEmpty()) "none reason=no-candidates" else "suggestions"}")
    if (candidates.isEmpty()) return null
    val response = FillResponse.Builder()
    for (credential in candidates) {
        val menu = autofillPresentation(context, credential.label)
        val dataset = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Dataset.Builder(Presentations.Builder().setMenuPresentation(menu).setDialogPresentation(menu).build())
        } else Dataset.Builder(menu)
        // Only advertise fields for which this candidate actually has data.
        if (credential.username.isNotEmpty()) target.usernameIds.forEach { dataset.setValue(it, null) }
        if (credential.password.isNotEmpty()) target.passwordIds.forEach { dataset.setValue(it, null) }
        val intent = Intent(context, AutofillAuthActivity::class.java)
            .putExtra(AUTOFILL_TARGET, target.toBundle())
            .putExtra(AUTOFILL_ENTRY, credential.uuid)
        response.addDataset(dataset.setAuthentication(autofillPendingIntent(context, intent).intentSender).build())
    }
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && target.passwordIds.isNotEmpty()) {
        response.setFillDialogTriggerIds(*target.passwordIds.toTypedArray())
    }
    return response.build()
}
