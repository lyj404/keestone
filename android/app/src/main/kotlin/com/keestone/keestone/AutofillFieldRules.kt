package com.keestone.keestone

import java.net.IDN
import java.util.Locale
import java.util.UUID

internal fun autofillHost(value: String): String? = try {
    IDN.toASCII(value.trimEnd('.'), IDN.USE_STD3_ASCII_RULES)
        .lowercase(Locale.ROOT)
        .takeIf { it.length <= 253 && '.' in it && it.any(Char::isLetter) }
} catch (_: IllegalArgumentException) {
    null
}

internal enum class LoginField { USERNAME, LOGIN_IDENTIFIER, PASSWORD, POSSIBLE_USERNAME, OTHER }

internal data class AutofillWebScope<Node>(
    val document: Node? = null,
    val host: String? = null,
    val scheme: String? = null,
    val form: Node? = null,
) {
    fun descend(node: Node, tag: String?, webHost: String?, webScheme: String?): AutofillWebScope<Node> {
        val frame = tag == "iframe" || tag == "frame" || tag == "fencedframe"
        val scope = if (webHost.isNullOrBlank()) {
            if (frame) AutofillWebScope() else this
        } else {
            val normalizedHost = autofillHost(webHost)
            val repeatsFormOrigin = !frame && tag != "html" && (form != null || tag == "form") &&
                scheme == "https" && webScheme == scheme && normalizedHost != null && normalizedHost == host
            if (repeatsFormOrigin) this else AutofillWebScope(node, normalizedHost, webScheme)
        }
        return if (tag == "form") scope.copy(form = node) else scope
    }
}

internal fun <Field> selectLoginUsername(scope: List<Field>, role: (Field) -> LoginField): Field? {
    val explicit = scope.filter { role(it) == LoginField.USERNAME }
    if (explicit.isNotEmpty()) return explicit.singleOrNull()

    val candidate = scope.singleOrNull {
        val fieldRole = role(it)
        fieldRole == LoginField.LOGIN_IDENTIFIER || fieldRole == LoginField.POSSIBLE_USERNAME
    } ?: return null
    val passwords = scope.count { role(it) == LoginField.PASSWORD }
    return candidate.takeIf {
        (passwords == 1 && scope.indexOf(it) < scope.indexOfFirst { field -> role(field) == LoginField.PASSWORD }) ||
            (passwords == 0 && role(it) == LoginField.LOGIN_IDENTIFIER)
    }
}

internal fun isStandaloneNativeUsername(role: LoginField, web: Boolean, scopeSize: Int): Boolean =
    !web && role == LoginField.POSSIBLE_USERNAME && scopeSize == 1

internal fun <Field, Node> selectFormlessLoginScope(
    focused: Field,
    fields: List<Field>,
    role: (Field) -> LoginField,
    webScope: (Field) -> AutofillWebScope<Node>,
    parent: (Field) -> Node?,
): List<Field> {
    val scope = webScope(focused)
    val container = parent(focused)
    if (scope.document == null || scope.host == null || scope.scheme != "https" ||
        scope.form != null || container == null
    ) return listOf(focused)
    val siblings = fields.filter {
        val candidate = webScope(it)
        candidate.document === scope.document && candidate.host == scope.host &&
            candidate.scheme == scope.scheme && candidate.form == null && parent(it) === container
    }
    val usernames = siblings.filter {
        role(it) == LoginField.USERNAME || role(it) == LoginField.LOGIN_IDENTIFIER ||
            role(it) == LoginField.POSSIBLE_USERNAME
    }
    val username = usernames.singleOrNull() ?: return listOf(focused)
    val password = siblings.singleOrNull { role(it) == LoginField.PASSWORD } ?: return listOf(focused)
    if (selectLoginUsername(siblings, role) != username || (focused != username && focused != password)) {
        return listOf(focused)
    }
    return listOf(username, password)
}

internal fun canOfferAutofill(
    standaloneNativeUsername: Boolean, userRequested: Boolean, hasMatches: Boolean, snapshotAvailable: Boolean = true,
): Boolean =
    !standaloneNativeUsername || userRequested || hasMatches || !snapshotAvailable

internal fun classifyLoginField(
    htmlTag: String?, attributes: Map<String, String>, hints: List<String>,
    nativeRole: LoginField, resourceId: String?,
): LoginField {
    val type = attributes["type"]?.lowercase(Locale.ROOT).orEmpty()
    val semantics = hints.map { it.lowercase(Locale.ROOT) } +
        attributes["autocomplete"].orEmpty().lowercase(Locale.ROOT).split(Regex("\\s+"))
    val fieldNames = listOfNotNull(resourceId, attributes["name"], attributes["id"])
        .map { it.lowercase(Locale.ROOT).filter(Char::isLetterOrDigit) }
    if ("disabled" in attributes || "readonly" in attributes || "hidden" in attributes ||
        type in setOf("hidden", "search") || semantics.any {
            it in setOf("new-password", "newpassword", "newusername", "one-time-code", "otp", "smsotp", "smsotpcode")
        } || fieldNames.any {
            it in setOf("otp", "otpcode", "totp", "totpcode", "onetimecode", "verificationcode", "smscode", "mfacode", "search", "searchbox",
                "newpassword", "confirmpassword", "repeatpassword", "passwordconfirmation")
        }
    ) return LoginField.OTHER
    if (htmlTag != null && (htmlTag != "input" || type !in setOf("", "text", "email", "tel", "password", "number"))) {
        return LoginField.OTHER
    }
    if (semantics.any { it in setOf("current-password", "password") }) return LoginField.PASSWORD
    if (semantics.any { it in setOf("username", "email", "emailaddress") }) return LoginField.USERNAME

    if (type == "password" || nativeRole == LoginField.PASSWORD) return LoginField.PASSWORD
    if (htmlTag == null && nativeRole == LoginField.USERNAME) return LoginField.USERNAME
    if ((htmlTag == "input" && type == "email") ||
        (htmlTag == null && fieldNames.any {
            it in setOf("emailorphone", "phoneoremail", "emailorphonenumber", "phonenumberoremail")
        }) ||
        (type in setOf("", "text", "email", "tel") && fieldNames.any {
            it in setOf("username", "login", "loginid", "loginname", "userid")
        })
    ) return LoginField.LOGIN_IDENTIFIER
    if ((htmlTag == "input" && type in setOf("", "text", "email", "tel")) || fieldNames.any {
            it in setOf("username", "login", "loginid", "account", "accountid", "email", "emailaddress", "userid")
        }
    ) return LoginField.POSSIBLE_USERNAME
    if (htmlTag == null && nativeRole == LoginField.POSSIBLE_USERNAME) return LoginField.POSSIBLE_USERNAME
    return LoginField.OTHER
}

internal fun matchesAutofillTarget(token: String, packageName: String, domain: String?): Boolean =
    if (domain == null) token == packageName else autofillHost(token) == domain

internal enum class AutofillWebTrustResult { UNVERIFIED, TRUSTED_BROWSER, VERIFIED_APP }

internal enum class AutofillFocus {
    USERNAME, PASSWORD;

    fun canFill(username: String, password: String): Boolean =
        when (this) {
            USERNAME -> username.isNotEmpty()
            PASSWORD -> password.isNotEmpty()
        }
}

internal fun <Credential> selectAutofillMatches(
    domain: String?,
    webTrust: AutofillWebTrustResult,
    canFillFocus: (Credential) -> Boolean = { true },
    matches: (String?) -> List<Credential>,
): List<Credential> {
    if (domain == null) return matches(null)
    if (webTrust == AutofillWebTrustResult.UNVERIFIED) return emptyList()
    val domainMatches = matches(domain)
    if (webTrust == AutofillWebTrustResult.TRUSTED_BROWSER) return domainMatches
    if (domainMatches.any(canFillFocus)) return domainMatches
    val packageMatches = matches(null)
    return if (domainMatches.isEmpty() || packageMatches.any(canFillFocus)) packageMatches else domainMatches
}

internal data class AutofillInlinePlan(val credentialCount: Int, val pickerPosition: Int?)

internal fun planAutofillInline(limit: Int, focusedMatches: Int): AutofillInlinePlan {
    if (limit <= 0) return AutofillInlinePlan(0, null)
    val credentialSlots = if (limit == 1) 1 else limit - 1
    val credentialCount = minOf(focusedMatches, credentialSlots)
    return AutofillInlinePlan(credentialCount, credentialCount.takeIf { it < limit })
}

internal fun newAutofillRequestIdentity(): String = UUID.randomUUID().toString()

internal fun permitsAutofillSigners(expected: Set<String>, current: Set<String>): Boolean =
    current.isNotEmpty() && expected.containsAll(current)
