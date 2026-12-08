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
import android.view.inputmethod.InlineSuggestionsRequest
import android.view.autofill.AutofillId
import android.service.autofill.InlinePresentation
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import java.util.concurrent.Executors

@RequiresApi(Build.VERSION_CODES.O)
class KeeStoneAutofillService : AutofillService() {
    private val worker = Executors.newFixedThreadPool(2)
    private val main = Handler(Looper.getMainLooper())
    private var requestNumber = 0L
    private var previousRequestNumber = 0L
    private var previousPackage: String? = null
    private var previousFocus: AutofillId? = null

    override fun onFillRequest(request: FillRequest, cancellationSignal: CancellationSignal, callback: FillCallback) {
        val number = ++requestNumber
        val requestId = newAutofillRequestIdentity().take(8)
        fun diagnostic(event: String) = AutofillDiagnostics.record(this, event, requestId)
        val context = request.fillContexts.lastOrNull()
        val inline = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) request.inlineSuggestionsRequest else null
        val inlineSlots = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) inline?.maxSuggestionCount ?: 0 else 0
        val userRequested = request.flags and FillRequest.FLAG_MANUAL_REQUEST != 0
        diagnostic("request received contexts=${request.fillContexts.size} inlineRequested=${inline != null} " +
            "inlineSlots=$inlineSlots userRequested=$userRequested")
        if (context == null) {
            callback.onSuccess(null)
            diagnostic("response submitted empty=true reason=no-context")
            return
        }
        var timedOut = false
        var submitted = false
        val timeout = Runnable {
            if (!cancellationSignal.isCanceled) {
                timedOut = true
                callback.onSuccess(null)
                diagnostic("response submitted empty=true reason=timeout")
                cancellationSignal.cancel()
            }
        }
        main.postDelayed(timeout, 3500)
        cancellationSignal.setOnCancelListener {
            main.post {
                main.removeCallbacks(timeout)
                if (!timedOut) diagnostic("request cancelled responseSubmitted=$submitted")
            }
        }
        worker.execute {
            if (cancellationSignal.isCanceled) return@execute
            val response = try {
                val packageName = context.structure.activityComponent?.packageName
                val focusedId = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) context.focusedId else null
                val focusChanged = recordFocus(number, packageName, focusedId)
                diagnostic("request target package=${packageName ?: "unknown"} " +
                    "focusChanged=${focusChanged ?: "unknown"}")
                AutofillTargetParser.parse(context, ::diagnostic)?.let {
                    responseFor(it.copy(requestId = requestId), cancellationSignal, inline, userRequested)
                }
            } catch (_: RuntimeException) {
                diagnostic("response=none reason=request-failed")
                null
            }
            main.post {
                main.removeCallbacks(timeout)
                if (!cancellationSignal.isCanceled) {
                    callback.onSuccess(response)
                    submitted = true
                    diagnostic("response submitted empty=${response == null}")
                }
            }
        }
    }

    @Synchronized
    private fun recordFocus(number: Long, packageName: String?, focusedId: AutofillId?): Boolean? {
        if (number <= previousRequestNumber) return null
        val focusChanged = if (number == previousRequestNumber + 1 && packageName != null &&
            packageName == previousPackage && previousFocus != null && focusedId != null
        ) previousFocus != focusedId else null
        previousRequestNumber = number
        previousPackage = packageName
        previousFocus = focusedId
        return focusChanged
    }

    override fun onDestroy() {
        worker.shutdownNow()
        main.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) = callback.onSuccess()

    private fun responseFor(
        target: AutofillTarget, signal: CancellationSignal, inline: InlineSuggestionsRequest?, userRequested: Boolean,
    ): FillResponse? {
        AutofillDiagnostics.record(this, "fields username=${target.usernameIds.size} " +
            "password=${target.passwordIds.size} hasDomain=${target.domain != null} focus=${target.focus?.name} " +
            "standaloneNativeUsername=${target.standaloneNativeUsername}", target.requestId)
        val verifiedTarget = if (target.domain != null) {
            val trust = AutofillWebTrust.verify(this, target.packageName, target.domain, signal, target.requestId)
            if (trust == AutofillWebTrustResult.UNVERIFIED) {
                AutofillDiagnostics.record(this, "response=none reason=unverified-web-target", target.requestId)
                return null
            }
            AutofillDiagnostics.record(this, "web-verification result=${trust.name}", target.requestId)
            target.copy(webTrust = trust)
        } else target
        if (signal.isCanceled) return null
        val snapshot = AutofillSnapshotReader.query(this, verifiedTarget, "request")
        val hasMatches = snapshot is AutofillSnapshotResult.Available && snapshot.matches.isNotEmpty()
        if (!canOfferAutofill(
                target.standaloneNativeUsername, userRequested, hasMatches,
                snapshotAvailable = snapshot is AutofillSnapshotResult.Available,
            )
        ) {
            AutofillDiagnostics.record(this, "response=none reason=standalone-username-without-package-match", target.requestId)
            return null
        }
        return when (snapshot) {
            is AutofillSnapshotResult.Available -> autofillResponse(this, verifiedTarget, snapshot.matches, inline)
            AutofillSnapshotResult.Unavailable -> unlockResponse(verifiedTarget, inline)
        }
    }

    @Suppress("DEPRECATION")
    private fun unlockResponse(target: AutofillTarget, inline: InlineSuggestionsRequest?): FillResponse {
        val intent = Intent(this, AutofillUnlockActivity::class.java)
            .putExtra(AUTOFILL_TARGET, target.toBundle()).putExtra(AUTOFILL_MANUAL, false)
        val label = getString(R.string.autofill_unlock_vault)
        val menu = autofillPresentation(this, label)
        val chip = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            intent.putExtra(AUTOFILL_INLINE, inline)
            AutofillInline.presentation(this, inline, 0, label)
        } else null
        val builder = FillResponse.Builder()
        val ids = target.ids.toTypedArray()
        val sender = autofillPendingIntent(this, intent).intentSender
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            builder.setAuthentication(ids, sender, Presentations.Builder().setMenuPresentation(menu).apply {
                chip?.let { setInlinePresentation(it) }
            }.build())
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && chip != null) {
            builder.setAuthentication(ids, sender, menu, chip)
        } else {
            builder.setAuthentication(ids, sender, menu)
        }
        AutofillDiagnostics.record(this, "response=unlock-vault inlineBuilt=${if (chip == null) 0 else 1}", target.requestId)
        return builder.build()
    }
}

internal const val AUTOFILL_TARGET = "autofillTarget"
internal const val AUTOFILL_ENTRY = "autofillEntry"
internal const val AUTOFILL_MANUAL = "autofillManual"
internal const val AUTOFILL_INLINE = "autofillInline"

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
internal fun autofillResponse(
    context: Context,
    target: AutofillTarget,
    matches: List<AutofillCredential>,
    inline: InlineSuggestionsRequest?,
): FillResponse {
    val candidates = matches.sortedByDescending { it.canFillFocus(target) }.take(10)
    val focusedMatches = candidates.count { it.canFillFocus(target) }
    val response = FillResponse.Builder()
    val inlineLimit = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) inline?.maxSuggestionCount ?: 0 else 0
    val inlinePlan = planAutofillInline(inlineLimit, focusedMatches)
    var inlineBuilt = 0
    for ((index, credential) in candidates.withIndex()) {
        val chip = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && index < inlinePlan.credentialCount) {
            AutofillInline.presentation(context, inline, index, credential.label)
        } else null
        if (chip != null) inlineBuilt++
        val dataset = autofillDatasetBuilder(context, credential.label, chip)
        if (credential.username.isNotEmpty()) target.usernameIds.forEach { dataset.setValue(it, null) }
        if (credential.password.isNotEmpty()) target.passwordIds.forEach { dataset.setValue(it, null) }
        val intent = Intent(context, AutofillAuthActivity::class.java)
            .putExtra(AUTOFILL_TARGET, target.toBundle())
            .putExtra(AUTOFILL_ENTRY, credential.uuid)
            .putExtra(AUTOFILL_MANUAL, false)
        response.addDataset(dataset.setAuthentication(autofillPendingIntent(context, intent).intentSender).build())
    }
    val label = context.getString(R.string.autofill_select_entry)
    val pickerPosition = inlinePlan.pickerPosition
    val selectionChip = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && pickerPosition != null) {
        AutofillInline.presentation(context, inline, pickerPosition, label)
    } else null
    if (selectionChip != null) inlineBuilt++
    val selection = autofillDatasetBuilder(context, label, selectionChip)
    target.ids.forEach { selection.setValue(it, null) }
    val selectionIntent = Intent(context, AutofillUnlockActivity::class.java)
        .putExtra(AUTOFILL_TARGET, target.toBundle())
        .putExtra(AUTOFILL_MANUAL, true)
    response.addDataset(selection.setAuthentication(autofillPendingIntent(context, selectionIntent).intentSender).build())
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && target.passwordIds.isNotEmpty()) {
        response.setFillDialogTriggerIds(*target.passwordIds.toTypedArray())
    }
    AutofillDiagnostics.record(context, "response=suggestions automatic=${candidates.size} " +
        "focusedMatches=$focusedMatches manual=true inlineBuilt=$inlineBuilt " +
        "inlinePlanned=${inlinePlan.credentialCount + if (pickerPosition == null) 0 else 1}", target.requestId)
    return response.build()
}

@Suppress("DEPRECATION")
private fun autofillDatasetBuilder(context: Context, label: String, chip: InlinePresentation?): Dataset.Builder {
    val menu = autofillPresentation(context, label)
    return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        Dataset.Builder(Presentations.Builder().setMenuPresentation(menu).setDialogPresentation(menu).apply {
            chip?.let { setInlinePresentation(it) }
        }.build())
    } else Dataset.Builder(menu).apply {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && chip != null) setInlinePresentation(chip)
    }
}
