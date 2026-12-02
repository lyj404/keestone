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

internal enum class LoginField { USERNAME, PASSWORD, POSSIBLE_USERNAME, OTHER }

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
            it in setOf("otp", "onetimecode", "verificationcode", "smscode", "search", "searchbox",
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
    if ((htmlTag == "input" && type in setOf("", "text", "email", "tel")) || fieldNames.any {
            it in setOf("username", "login", "loginid", "account", "accountid", "email", "emailaddress", "userid")
        }
    ) return LoginField.POSSIBLE_USERNAME
    return LoginField.OTHER
}

internal fun matchesAutofillTarget(token: String, packageName: String, domain: String?): Boolean =
    if (domain == null) token == packageName else autofillHost(token) == domain

internal fun newAutofillRequestIdentity(): String = UUID.randomUUID().toString()
