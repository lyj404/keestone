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
        assertEquals(LoginField.POSSIBLE_USERNAME, classifyLoginField(null, emptyMap(), emptyList(), LoginField.OTHER, "user_name"))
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

    @Test fun overlappingRequestsHaveDistinctIntentIdentities() {
        val identities = List(100) { newAutofillRequestIdentity() }
        assertEquals(identities.size, identities.toSet().size)
    }

    private fun html(vararg attributes: Pair<String, String>) =
        classifyLoginField("input", attributes.toMap(), emptyList(), LoginField.OTHER, null)
}
