package com.keestone.keestone

import android.app.Activity
import android.app.KeyguardManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.service.autofill.Dataset
import android.view.autofill.AutofillManager
import android.view.autofill.AutofillValue
import androidx.annotation.RequiresApi
import androidx.appcompat.app.AppCompatActivity
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat

@RequiresApi(Build.VERSION_CODES.O)
class AutofillAuthActivity : AppCompatActivity() {
    private val requestId get() = intent.getBundleExtra(AUTOFILL_TARGET)?.getString("requestId")
    private val keyguard get() = getSystemService(KeyguardManager::class.java)
    private val legacy get() = Build.VERSION.SDK_INT < Build.VERSION_CODES.R
    private var confirmingDeviceCredential = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        confirmingDeviceCredential = savedInstanceState?.getBoolean("confirmingDeviceCredential") ?: false
        if (confirmingDeviceCredential) return
        AutofillDiagnostics.record(this, "authentication started", requestId)
        val biometric = BiometricManager.Authenticators.BIOMETRIC_WEAK
        val authenticators = if (legacy) biometric else biometric or BiometricManager.Authenticators.DEVICE_CREDENTIAL
        if (BiometricManager.from(this).canAuthenticate(authenticators) != BiometricManager.BIOMETRIC_SUCCESS) {
            if (legacy && keyguard?.isDeviceSecure == true) confirmDeviceCredential()
            else finishCancelled("unavailable")
            return
        }
        val prompt = BiometricPrompt(this, ContextCompat.getMainExecutor(this), object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) = finishAuthenticated()

            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                val allowCredential = errorCode in setOf(
                    BiometricPrompt.ERROR_NEGATIVE_BUTTON, BiometricPrompt.ERROR_LOCKOUT,
                    BiometricPrompt.ERROR_LOCKOUT_PERMANENT, BiometricPrompt.ERROR_HW_UNAVAILABLE,
                )
                if (legacy && allowCredential && keyguard?.isDeviceSecure == true) confirmDeviceCredential()
                else finishCancelled("device-auth-error code=$errorCode")
            }
        })
        if (savedInstanceState != null) return
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(getString(R.string.autofill_auth_title))
            .setSubtitle(getString(R.string.autofill_auth_subtitle))
            .setAllowedAuthenticators(authenticators)
        if (legacy) info.setNegativeButtonText(getString(
            if (keyguard?.isDeviceSecure == true) R.string.autofill_use_device_credential else android.R.string.cancel,
        ))
        prompt.authenticate(info.build())
    }

    @Suppress("DEPRECATION")
    private fun confirmDeviceCredential() {
        val confirmation = keyguard?.createConfirmDeviceCredentialIntent(getString(R.string.autofill_auth_title), null)
            ?: return finishCancelled("credential-unavailable")
        try {
            startActivityForResult(confirmation, CONFIRM_DEVICE)
            confirmingDeviceCredential = true
        } catch (_: ActivityNotFoundException) {
            finishCancelled("credential-unavailable")
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putBoolean("confirmingDeviceCredential", confirmingDeviceCredential)
        super.onSaveInstanceState(outState)
    }

    @Deprecated("Receives the legacy Android 8–10 credential confirmation result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != CONFIRM_DEVICE) return
        if (resultCode == Activity.RESULT_OK) finishAuthenticated() else finishCancelled("device-auth-cancelled")
    }

    @Suppress("DEPRECATION")
    private fun finishAuthenticated() {
        val target = intent.getBundleExtra(AUTOFILL_TARGET)?.let(AutofillTarget::fromBundle)
            ?: return finishCancelled("missing-target")
        val uuid = intent.getStringExtra(AUTOFILL_ENTRY) ?: return finishCancelled("missing-selection")
        val selectedUuid = uuid.takeIf { intent.getBooleanExtra(AUTOFILL_MANUAL, false) }
        val snapshot = AutofillSnapshotReader.query(this, target, "authentication", selectedUuid)
        val credential = (snapshot as? AutofillSnapshotResult.Available)?.matches?.firstOrNull { it.uuid == uuid }
            ?: return finishCancelled("candidate-unavailable")
        val usernames = target.usernameIds.takeIf { credential.username.isNotEmpty() }.orEmpty()
        val passwords = target.passwordIds.takeIf { credential.password.isNotEmpty() }.orEmpty()
        if (usernames.isEmpty() && passwords.isEmpty()) return finishCancelled("no-field-values")
        val dataset = Dataset.Builder(autofillPresentation(this, credential.label))
        usernames.forEach { dataset.setValue(it, AutofillValue.forText(credential.username)) }
        passwords.forEach { dataset.setValue(it, AutofillValue.forText(credential.password)) }
        setResult(Activity.RESULT_OK, Intent().putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, dataset.build()))
        AutofillDiagnostics.record(this, "fill result=returned username=${usernames.size} password=${passwords.size}", requestId)
        finish()
    }

    private fun finishCancelled(reason: String) {
        AutofillDiagnostics.record(this, "fill result=cancelled reason=$reason", requestId)
        setResult(Activity.RESULT_CANCELED)
        finish()
    }

    private companion object {
        const val CONFIRM_DEVICE = 1
    }
}
