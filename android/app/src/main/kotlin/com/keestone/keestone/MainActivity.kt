package com.keestone.keestone

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Build
import android.provider.Settings
import android.view.WindowManager
import android.view.autofill.AutofillManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private var autofillChannel: MethodChannel? = null
    private var updateChannel: MethodChannel? = null
    private var unlockRequest: String? = null

    private fun receiveAutofillUnlock(intent: Intent) {
        val token = intent.getStringExtra(AUTOFILL_UNLOCK_REQUEST)
        if (token == unlockRequest || !AutofillUnlockRequests.contains(token)) return
        unlockRequest?.let { AutofillUnlockRequests.complete(it, false) }
        unlockRequest = token
        autofillChannel?.invokeMethod("vaultUnlockRequested", null)
    }

    override fun onPostCreate(savedInstanceState: Bundle?) {
        super.onPostCreate(savedInstanceState)
        receiveAutofillUnlock(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        receiveAutofillUnlock(intent)
    }

    override fun onDestroy() {
        if (isFinishing) unlockRequest?.let { AutofillUnlockRequests.complete(it, false) }
        super.onDestroy()
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        autofillChannel?.setMethodCallHandler(null)
        autofillChannel = null
        updateChannel?.setMethodCallHandler(null)
        updateChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }


    private fun isDefaultAutofillService(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val manager = getSystemService(AutofillManager::class.java) ?: return false
        return manager.hasEnabledAutofillServices()
    }

    private fun requestSetAutofillService() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        try {
            startActivity(Intent(Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE).apply {
                data = Uri.parse("package:$packageName")
            })
        } catch (_: ActivityNotFoundException) {
        }
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine? {
        return FlutterEngineCache.getInstance().get(KeeStoneApplication.ENGINE_ID)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        updateChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.keestone.keestone/update")
        updateChannel?.setMethodCallHandler { call, result ->
            if (call.method != "installApk") {
                result.notImplemented()
            } else {
                try {
                    result.success(openUpdateInstaller(this, call.arguments as? String))
                } catch (error: Exception) {
                    result.error("update_install_failed", error.message, null)
                }
            }
        }
        autofillChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.keestone.keestone/autofill")
        autofillChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "pendingVaultUnlock" -> {
                    val token = unlockRequest?.takeIf(AutofillUnlockRequests::contains)
                    val selection = token?.let(AutofillUnlockRequests::selection)
                    result.success(token?.let {
                        mapOf("token" to it, "target" to selection?.targetLabel,
                            "username" to selection?.username, "password" to selection?.password,
                            "associationPackage" to selection?.associationPackage)
                    })
                }
                "completeVaultUnlock" -> {
                    val token = call.argument<String>("token")
                    val ready = call.argument<Boolean>("ready") == true
                    if (token != null && token == unlockRequest) {
                        val uuid = call.argument<String>("uuid")
                        if (AutofillUnlockRequests.complete(token, ready, uuid)) {
                            unlockRequest = null
                            moveTaskToBack(true)
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.keestone.keestone/privacy",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setSecureScreen" -> {
                    val enabled = call.arguments as? Boolean ?: false
                    runOnUiThread {
                        if (enabled) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                    }
                    result.success(null)
                }
                "moveTaskToBack" -> {
                    runOnUiThread {
                        result.success(moveTaskToBack(true))
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.keestone.keestone/autofill_control",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isDefaultService" -> {
                    result.success(isDefaultAutofillService())
                }
                "requestSetDefault" -> {
                    requestSetAutofillService()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.keestone.keestone/external_url",
        ).setMethodCallHandler { call, result ->
            if (call.method != "openUrl") {
                result.notImplemented()
                return@setMethodCallHandler
            }

            val url = call.argument<String>("url")
            val uri = url?.let(Uri::parse)
            val scheme = uri?.scheme?.lowercase()
            if (
                uri == null ||
                uri.host.isNullOrEmpty() ||
                (scheme != "http" && scheme != "https")
            ) {
                result.success(false)
                return@setMethodCallHandler
            }

            try {
                val intent = Intent(Intent.ACTION_VIEW, uri).apply {
                    addCategory(Intent.CATEGORY_BROWSABLE)
                }
                startActivity(intent)
                result.success(true)
            } catch (_: ActivityNotFoundException) {
                result.success(false)
            } catch (_: IllegalArgumentException) {
                result.success(false)
            } catch (_: SecurityException) {
                result.success(false)
            }
        }
    }
}
