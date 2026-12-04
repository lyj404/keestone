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
    val requestId: String? = null,
    val standaloneNativeUsername: Boolean = false,
) {
    val ids get() = usernameIds + passwordIds

    fun toBundle() = Bundle().apply {
        putString("packageId", packageName)
        putString("domain", domain)
        putString("focus", focus?.name)
        putString("webTrust", webTrust.name)
        putString("requestId", requestId)
        putBoolean("standaloneNativeUsername", standaloneNativeUsername)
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
            return AutofillTarget(
                packageName, domain, usernames, passwords, focus, webTrust,
                bundle.getString("requestId"), bundle.getBoolean("standaloneNativeUsername"),
            )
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
        val webScope: AutofillWebScope<ViewNode>,
    )

    fun parse(context: FillContext, diagnostic: (String) -> Unit): AutofillTarget? {
        fun reject(reason: String): AutofillTarget? {
            diagnostic("response=none reason=no-target detail=$reason")
            return null
        }
        val structure = context.structure
        val packageName = structure.activityComponent?.packageName ?: return reject("missing-package")
        val focusedId = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) context.focusedId else null
        var focusExclusion = "focus-node-missing"
        for (i in 0 until structure.windowNodeCount) {
            val fields = mutableListOf<Field>()
            collect(structure.getWindowNodeAt(i).rootViewNode, emptyList(), AutofillWebScope(), false, fields) { node, reason ->
                if (if (focusedId != null) node.autofillId == focusedId else node.isFocused) {
                    focusExclusion = reason
                }
            }
            val focusedFields = fields.filter { if (focusedId != null) it.id == focusedId else it.focused }
            if (focusedFields.size > 1) focusExclusion = "ambiguous-focus"
            val focused = focusedFields.singleOrNull() ?: continue
            val webScope = focused.webScope
            diagnostic("focus-node candidate=true role=${focused.role} web=${focused.web} form=${webScope.form != null}")
            val domain = if (focused.web) {
                val document = webScope.document ?: return reject("missing-web-origin")
                // Android 8 exposes the host without the scheme.
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return reject("web-scheme-unavailable")
                if (document.webScheme != "https") return reject("web-scheme-not-https")
                webScope.host ?: return reject("invalid-web-host")
            } else null
            val peers = fields.filter {
                it.web == focused.web && it.webScope.document === webScope.document && it.webScope.form === webScope.form
            }
            val scope = when {
                !focused.web -> nativeScope(focused, peers)
                webScope.form != null -> peers
                else -> listOf(focused)
            }
            val password = scope.filter { it.role == LoginField.PASSWORD }.singleOrNull()
            val usernameScope = if (focused.web) scope else scope.filter { field ->
                field.role != LoginField.POSSIBLE_USERNAME ||
                    (password != null && field.parents.lastOrNull() === password.parents.lastOrNull())
            }
            val username = selectLoginUsername(usernameScope, Field::role)
            val formlessUsername = focused.role == LoginField.POSSIBLE_USERNAME && focused.web &&
                webScope.form == null && isFormlessLoginUsername(focused, peers, Field::role) { first, second ->
                    val parent = first.parents.lastOrNull()
                    parent != null && parent === second.parents.lastOrNull()
                }
            return when (focused.role) {
                LoginField.USERNAME -> AutofillTarget(
                    packageName, domain, listOf(focused.id),
                    listOfNotNull(password?.id.takeIf { !focused.web || username == focused }), AutofillFocus.USERNAME,
                )
                LoginField.PASSWORD -> AutofillTarget(
                    packageName, domain, listOfNotNull(username?.id.takeIf { !focused.web || password == focused }),
                    listOf(focused.id), AutofillFocus.PASSWORD,
                )
                LoginField.LOGIN_IDENTIFIER, LoginField.POSSIBLE_USERNAME -> if (username == focused || formlessUsername) {
                    AutofillTarget(
                        packageName, domain, listOf(focused.id), listOfNotNull(password?.id), AutofillFocus.USERNAME,
                    )
                } else if (isStandaloneNativeUsername(focused.role, focused.web, scope.size)) {
                    AutofillTarget(
                        packageName, null, listOf(focused.id), emptyList(), AutofillFocus.USERNAME,
                        standaloneNativeUsername = true,
                    )
                } else {
                    diagnostic("username-scope fields=${usernameScope.size} " +
                        "passwords=${scope.count { it.role == LoginField.PASSWORD }}")
                    reject("username-not-selected")
                }
                LoginField.OTHER -> reject("unsupported-login-field")
            }
        }
        diagnostic("focus-node candidate=false observed=${focusExclusion != "focus-node-missing"}")
        return reject(focusExclusion)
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
            InputType.TYPE_CLASS_PHONE -> LoginField.POSSIBLE_USERNAME
            else -> LoginField.OTHER
        }
    }

    private fun collect(
        node: ViewNode, parents: List<ViewNode>, previousScope: AutofillWebScope<ViewNode>,
        inWeb: Boolean, fields: MutableList<Field>,
        onExcluded: (ViewNode, String) -> Unit,
    ) {
        if (node.visibility != View.VISIBLE || node.isAssistBlocked) {
            onExcluded(node, "hidden-or-blocked-focus")
            return
        }
        val html = node.htmlInfo
        val tag = html?.tag?.lowercase(Locale.ROOT)
        val scheme = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) node.webScheme else null
        val webScope = previousScope.descend(node, tag, node.webDomain, scheme)
        val web = inWeb || webScope.document != null || html != null || node.className == "android.webkit.WebView"
        val id = node.autofillId
        val exclusion = when {
            id == null -> "focus-id-missing"
            !node.isEnabled -> "focus-disabled"
            node.autofillType != View.AUTOFILL_TYPE_TEXT && tag != "input" -> "focus-not-text-input"
            else -> null
        }
        if (exclusion == null && id != null) {
            val attributes = html?.attributes.orEmpty().associate { it.first.lowercase(Locale.ROOT) to it.second }
            val role = classifyLoginField(tag, attributes, node.autofillHints.orEmpty().toList(), nativeRole(node.inputType), node.idEntry)
            fields.add(Field(id, role, node.isFocused, parents, web, webScope))
        } else if (exclusion != null) {
            onExcluded(node, exclusion)
        }
        val ancestors = parents + node
        for (i in 0 until node.childCount) {
            collect(node.getChildAt(i), ancestors, webScope, web, fields, onExcluded)
        }
    }
}
