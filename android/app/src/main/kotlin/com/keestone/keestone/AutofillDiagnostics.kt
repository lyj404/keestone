package com.keestone.keestone

import android.content.Context
import android.util.Log
import java.io.File
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

internal object AutofillDiagnostics {
    private const val FILE_NAME = "android-autofill.log"
    private const val MAX_BYTES = 64 * 1024L
    private val clock = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.ROOT).apply {
        timeZone = TimeZone.getTimeZone("UTC")
    }

    @Synchronized
    fun record(context: Context, event: String, requestId: String? = null) {
        try {
            val request = requestId?.let { "requestId=$it " }.orEmpty()
            val line = "${clock.format(Date())} [Android Autofill] $request$event\n"
            val file = File(context.filesDir, FILE_NAME)
            if (file.length() + line.toByteArray().size > MAX_BYTES) {
                if (!file.renameTo(File(context.filesDir, "$FILE_NAME.1"))) {
                    file.writeText(line)
                    return
                }
            }
            file.appendText(line)
        } catch (_: IOException) {
            Log.w("KeeStoneAutofill", "Could not persist autofill diagnostic")
        } catch (_: SecurityException) {
            Log.w("KeeStoneAutofill", "Could not persist autofill diagnostic")
        }
    }
}
