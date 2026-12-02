package com.keestone.keestone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AutofillFieldRulesTest {
    @Test fun explicitWebUsernameWorksWithoutType() {
        assertEquals(LoginField.USERNAME, html("autocomplete" to "section-login username"))
        assertEquals(LoginField.POSSIBLE_USERNAME, html("type" to "text"))
    }

    @Test fun unsafeAndUnrelatedWebFieldsAreExcluded() {
        for (attributes in listOf(
            arrayOf("type" to "search"), arrayOf("autocomplete" to "one-time-code", "type" to "tel"),
            arrayOf("type" to "password", "autocomplete" to "new-password"),
            arrayOf("type" to "text", "readonly" to ""), arrayOf("type" to "hidden"),
            arrayOf("disabled" to "", "autocomplete" to "username"),
        )) {
            assertEquals(LoginField.OTHER, html(*attributes))
        }
        assertEquals(LoginField.PASSWORD, html("autocomplete" to "current-password"))
    }

    @Test fun nativeEmailTypeWorksWithoutHints() {
        assertEquals(LoginField.USERNAME, classifyLoginField(null, emptyMap(), emptyList(), LoginField.USERNAME, null))
        assertEquals(LoginField.OTHER, classifyLoginField(null, emptyMap(), emptyList(), LoginField.PASSWORD, "confirm_password"))
        assertEquals(LoginField.LOGIN_IDENTIFIER, classifyLoginField(null, emptyMap(), emptyList(), LoginField.OTHER, "user_name"))
    }

    @Test fun webViewPasswordCanBeExposedOnlyThroughNativeMetadata() {
        assertEquals(
            LoginField.PASSWORD,
            classifyLoginField("input", mapOf("type" to "text"), emptyList(), LoginField.PASSWORD, null),
        )
    }

    @Test fun packageAndWebTargetsAreExactAndIndependent() {
        assertTrue(matchesAutofillTarget("com.example", "com.example", null))
        assertFalse(matchesAutofillTarget("com.example", "another.com.example", null))
        assertTrue(matchesAutofillTarget("EXAMPLE.COM.", "com.browser", "example.com"))
        assertFalse(matchesAutofillTarget("login.example.com", "com.browser", "example.com"))
        assertFalse(matchesAutofillTarget("com.browser", "com.browser", "example.com"))
        assertEquals("xn--bcher-kva.example", autofillHost("bücher.example"))
        assertNull(autofillHost("example.com@different.example"))
    }

    @Test fun twoStepLoginAcceptsOneCredibleIdentifierWithoutAPassword() {
        val email = html("type" to "email")
        val login = html("type" to "text", "name" to "login_id")
        val nativeLogin = classifyLoginField(null, emptyMap(), emptyList(), LoginField.OTHER, "user_name")
        for (identifier in listOf(email, login, nativeLogin)) {
            assertEquals(LoginField.LOGIN_IDENTIFIER, selectLoginUsername(listOf(identifier)) { it })
        }
    }

    @Test fun twoStepLoginRejectsGenericExcludedOrAmbiguousFields() {
        val generic = html("type" to "text")
        val login = html("id" to "username")
        val password = html("type" to "password")
        val excluded = listOf(
            html("type" to "search", "name" to "login"),
            html("type" to "email", "readonly" to ""),
            html("type" to "email", "disabled" to ""),
            html("type" to "email", "hidden" to ""),
            html("type" to "tel", "name" to "login", "autocomplete" to "one-time-code"),
        )
        for (field in excluded + generic) {
            assertNull(selectLoginUsername(listOf(field)) { it })
        }
        assertNull(selectLoginUsername(listOf(login, generic)) { it })
        assertNull(selectLoginUsername(listOf(login, password, password)) { it })
        assertEquals(generic, selectLoginUsername(listOf(generic, password)) { it })
    }

    @Test fun weakUsernameMustPrecedeThePasswordAndOtpNamesAreExcluded() {
        val generic = LoginField.POSSIBLE_USERNAME
        val password = LoginField.PASSWORD
        assertNull(selectLoginUsername(listOf(password, generic)) { it })
        assertEquals(generic, selectLoginUsername(listOf(generic, password)) { it })
        assertEquals(LoginField.OTHER, html("name" to "mfa_code"))
        assertEquals(LoginField.OTHER, html("id" to "otpcode"))
    }

    @Test fun signedApplicationRequiresAllCurrentSigners() {
        assertTrue(permitsAutofillSigners(setOf("old", "current"), setOf("current")))
        assertFalse(permitsAutofillSigners(setOf("old"), setOf("current")))
        assertFalse(permitsAutofillSigners(setOf("old"), emptySet()))
        assertFalse(permitsAutofillSigners(setOf("old"), setOf("old", "other")))
    }

    @Test fun overlappingRequestsHaveDistinctIntentIdentities() {
        val identities = List(100) { newAutofillRequestIdentity() }
        assertEquals(identities.size, identities.toSet().size)
    }

    private fun html(vararg attributes: Pair<String, String>) =
        classifyLoginField("input", attributes.toMap(), emptyList(), LoginField.OTHER, null)
}
