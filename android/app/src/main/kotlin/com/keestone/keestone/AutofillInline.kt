package com.keestone.keestone

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.service.autofill.InlinePresentation
import android.view.inputmethod.InlineSuggestionsRequest
import androidx.annotation.RequiresApi
import androidx.autofill.inline.UiVersions
import androidx.autofill.inline.v1.InlineSuggestionUi

@RequiresApi(Build.VERSION_CODES.R)
internal object AutofillInline {
    @SuppressLint("RestrictedApi")
    fun presentation(context: Context, request: InlineSuggestionsRequest?, position: Int, label: String): InlinePresentation? {
        if (request == null || position !in 0 until request.maxSuggestionCount) return null
        val specs = request.inlinePresentationSpecs
        val spec = specs.getOrNull(position) ?: specs.lastOrNull() ?: return null
        return try {
            if (UiVersions.INLINE_UI_VERSION_1 !in UiVersions.getVersions(spec.style)) return null
            val attributionIntent = PendingIntent.getActivity(context, 0,
                Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
            val content = InlineSuggestionUi.newContentBuilder(attributionIntent).setTitle(label).build()
            InlinePresentation(content.slice, spec, false)
        } catch (_: RuntimeException) {
            null
        }
    }
}
