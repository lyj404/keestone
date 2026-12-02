package com.keestone.keestone

import android.app.assist.AssistStructure.ViewNode
import android.os.Build
import android.os.Bundle
import android.service.autofill.FillContext
import android.text.InputType
import android.view.View
import android.view.autofill.AutofillId
import androidx.annotation.RequiresApi
import java.util.Locale

@RequiresApi(Build.VERSION_CODES.O)
internal data class AutofillTarget(
    val packageName: String,
    val domain: String?,
    val usernameIds: List<AutofillId>,
    val passwordIds: List<AutofillId>,
    val focus: AutofillFocus?,
    val webTrust: AutofillWebTrustResult = AutofillWebTrustResult.UNVERIFIED,
) {
    val ids get() = usernameIds + passwordIds

    fun toBundle() = Bundle().apply {
        putString("packageId", packageName)
        putString("domain", domain)
        putString("focus", focus?.name)
        putString("webTrust", webTrust.name)
        putParcelableArrayList("usernameIds", ArrayList(usernameIds))
        putParcelableArrayList("passwordIds", ArrayList(passwordIds))
    }

    companion object {
        @Suppress("DEPRECATION")
        fun fromBundle(bundle: Bundle): AutofillTarget? {
            val packageName = bundle.getString("packageId") ?: return null
            val usernames = bundle.getParcelableArrayList<AutofillId>("usernameIds").orEmpty()
            val passwords = bundle.getParcelableArrayList<AutofillId>("passwordIds").orEmpty()
            if (usernames.isEmpty() && passwords.isEmpty()) return null
            val domain = bundle.getString("domain")
            val focusName = bundle.getString("focus")
            val focus = AutofillFocus.entries.firstOrNull { it.name == focusName }
            val trustName = bundle.getString("webTrust")
            val webTrust = AutofillWebTrustResult.entries.firstOrNull { it.name == trustName }
                ?: AutofillWebTrustResult.UNVERIFIED
            return AutofillTarget(packageName, domain, usernames, passwords, focus, webTrust)
        }
    }
}

@RequiresApi(Build.VERSION_CODES.O)
internal object AutofillTargetParser {
    private data class Field(
        val id: AutofillId,
        val role: LoginField,
        val focused: Boolean,
        val parents: List<ViewNode>,
        val web: Boolean,
        val document: ViewNode?,
        val form: ViewNode?,
    )

    fun parse(context: FillContext): AutofillTarget? {
        val structure = context.structure
        val packageName = structure.activityComponent?.packageName ?: return null
        val focusedId = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) context.focusedId else null
        for (i in 0 until structure.windowNodeCount) {
            val fields = mutableListOf<Field>()
            collect(structure.getWindowNodeAt(i).rootViewNode, emptyList(), null, null, false, fields)
            val focused = fields.singleOrNull { if (focusedId != null) it.id == focusedId else it.focused }
                ?: continue
            val domain = if (focused.web) {
                val document = focused.document ?: return null
                // Android 8 exposes the host without the scheme.
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P || document.webScheme != "https") return null
                autofillHost(document.webDomain ?: return null) ?: return null
            } else null
            val peers = fields.filter { it.web == focused.web && it.document === focused.document && it.form === focused.form }
            val scope = when {
                !focused.web -> nativeScope(focused, peers)
                focused.form != null -> peers
                else -> listOf(focused)
            }
            val password = scope.filter { it.role == LoginField.PASSWORD }.singleOrNull()
            val usernameScope = if (focused.web) scope else scope.filter { field ->
                field.role != LoginField.POSSIBLE_USERNAME ||
                    (password != null && field.parents.lastOrNull() === password.parents.lastOrNull())
            }
            val username = selectLoginUsername(usernameScope, Field::role)
            return when (focused.role) {
                LoginField.USERNAME -> AutofillTarget(
                    packageName, domain, listOf(focused.id), listOfNotNull(password?.id), AutofillFocus.USERNAME,
                )
                LoginField.PASSWORD -> AutofillTarget(
                    packageName, domain, listOfNotNull(username?.id), listOf(focused.id), AutofillFocus.PASSWORD,
                )
                LoginField.LOGIN_IDENTIFIER, LoginField.POSSIBLE_USERNAME -> if (username == focused) {
                    AutofillTarget(
                        packageName, domain, listOf(focused.id), listOfNotNull(password?.id), AutofillFocus.USERNAME,
                    )
                } else null
                LoginField.OTHER -> null
            }
        }
        return null
    }

    private fun nativeScope(focused: Field, fields: List<Field>): List<Field> {
        val partner = if (focused.role == LoginField.PASSWORD) LoginField.USERNAME else LoginField.PASSWORD
        for (parent in focused.parents.asReversed()) {
            val siblings = fields.filter { parent in it.parents }
            if (siblings.any { it.role == partner } ||
                (partner == LoginField.USERNAME && siblings.any {
                    it.role == LoginField.LOGIN_IDENTIFIER || it.role == LoginField.POSSIBLE_USERNAME
                })
            ) return siblings
        }
        return listOf(focused)
    }

    private fun nativeRole(inputType: Int): LoginField {
        val variation = inputType and InputType.TYPE_MASK_VARIATION
        return when (inputType and InputType.TYPE_MASK_CLASS) {
            InputType.TYPE_CLASS_TEXT -> when (variation) {
                InputType.TYPE_TEXT_VARIATION_PASSWORD,
                InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD,
                InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD -> LoginField.PASSWORD
                InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS,
                InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS -> LoginField.USERNAME
                InputType.TYPE_TEXT_VARIATION_NORMAL,
                InputType.TYPE_TEXT_VARIATION_WEB_EDIT_TEXT -> if (inputType and InputType.TYPE_TEXT_FLAG_MULTI_LINE == 0) {
                    LoginField.POSSIBLE_USERNAME
                } else LoginField.OTHER
                else -> LoginField.OTHER
            }
            InputType.TYPE_CLASS_NUMBER -> if (variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD) {
                LoginField.PASSWORD
            } else LoginField.OTHER
            else -> LoginField.OTHER
        }
    }

    private fun collect(
        node: ViewNode, parents: List<ViewNode>, previousDocument: ViewNode?, previousForm: ViewNode?,
        inWeb: Boolean, fields: MutableList<Field>,
    ) {
        if (node.visibility != View.VISIBLE || node.isAssistBlocked) return
        val document = if (node.webDomain.isNullOrBlank()) previousDocument else node
        val html = node.htmlInfo
        val tag = html?.tag?.lowercase(Locale.ROOT)
        val web = inWeb || document != null || html != null || node.className == "android.webkit.WebView"
        // An iframe with unavailable origin must not inherit its parent's credentials.
        val currentDocument = if (tag == "iframe" && document === previousDocument) null else document
        val form = when {
            tag == "form" -> node
            currentDocument !== previousDocument -> null
            else -> previousForm
        }
        val id = node.autofillId
        if (id != null && node.isEnabled && (node.autofillType == View.AUTOFILL_TYPE_TEXT || tag == "input")) {
            val attributes = html?.attributes.orEmpty().associate { it.first.lowercase(Locale.ROOT) to it.second }
            val role = classifyLoginField(tag, attributes, node.autofillHints.orEmpty().toList(), nativeRole(node.inputType), node.idEntry)
            fields.add(Field(id, role, node.isFocused, parents, web, currentDocument, form))
        }
        val ancestors = parents + node
        for (i in 0 until node.childCount) {
            collect(node.getChildAt(i), ancestors, currentDocument, form, web, fields)
        }
    }
}
