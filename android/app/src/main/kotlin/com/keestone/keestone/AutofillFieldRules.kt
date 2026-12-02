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

internal fun <Credential> selectAutofillMatches(
    domain: String?,
    webTrust: AutofillWebTrustResult,
    matches: (String?) -> List<Credential>,
): List<Credential> {
    if (domain == null) return matches(null)
    if (webTrust == AutofillWebTrustResult.UNVERIFIED) return emptyList()
    val domainMatches = matches(domain)
    return if (domainMatches.isEmpty() && webTrust == AutofillWebTrustResult.VERIFIED_APP) {
        matches(null)
    } else domainMatches
}

internal fun newAutofillRequestIdentity(): String = UUID.randomUUID().toString()

internal fun permitsAutofillSigners(expected: Set<String>, current: Set<String>): Boolean =
    current.isNotEmpty() && expected.containsAll(current)
