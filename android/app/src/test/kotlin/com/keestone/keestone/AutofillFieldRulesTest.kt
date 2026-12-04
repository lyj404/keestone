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

    @Test fun nativeCombinedEmailAndPhoneIdsIdentifyAnAccountField() {
        for (id in listOf("email_or_phone", "phone_or_email", "email_or_phone_number")) {
            val role = classifyLoginField(null, emptyMap(), emptyList(), LoginField.POSSIBLE_USERNAME, id)
            assertEquals(LoginField.LOGIN_IDENTIFIER, selectLoginUsername(listOf(role)) { it })
        }
        assertEquals(
            LoginField.OTHER,
            classifyLoginField(null, emptyMap(), listOf("smsOTPCode"), LoginField.POSSIBLE_USERNAME, "email_or_phone"),
        )
        assertEquals(LoginField.POSSIBLE_USERNAME, html("name" to "email_or_phone"))
    }

    @Test fun standaloneNativeUsernameFallbackExcludesWebAndNonLoginFields() {
        assertTrue(isStandaloneNativeUsername(LoginField.POSSIBLE_USERNAME, web = false, scopeSize = 1))
        assertFalse(isStandaloneNativeUsername(LoginField.POSSIBLE_USERNAME, web = true, scopeSize = 1))
        assertFalse(isStandaloneNativeUsername(LoginField.POSSIBLE_USERNAME, web = false, scopeSize = 2))
        assertFalse(isStandaloneNativeUsername(LoginField.OTHER, web = false, scopeSize = 1))
        assertFalse(isStandaloneNativeUsername(LoginField.PASSWORD, web = false, scopeSize = 1))
    }

    @Test fun standaloneNativeUsernameNeedsAPackageMatchOrAnExplicitAutofillRequest() {
        val packageName = "com.facebook.katana"
        fun canOffer(binding: String, userRequested: Boolean = false) = canOfferAutofill(
            standaloneNativeUsername = true, userRequested = userRequested,
            hasMatches = matchesAutofillTarget(binding, packageName, domain = null),
        )

        assertTrue(canOffer(packageName))
        assertFalse(canOffer("com.example.app"))
        assertFalse(canOffer("facebook.com"))
        assertTrue(canOffer("com.example.app", userRequested = true))
        assertTrue(canOfferAutofill(standaloneNativeUsername = false, userRequested = false, hasMatches = false))
    }

    @Test fun weakUsernameMustPrecedeThePasswordAndOtpNamesAreExcluded() {
        val generic = LoginField.POSSIBLE_USERNAME
        val password = LoginField.PASSWORD
        assertNull(selectLoginUsername(listOf(password, generic)) { it })
        assertEquals(generic, selectLoginUsername(listOf(generic, password)) { it })
        assertEquals(LoginField.OTHER, html("name" to "mfa_code"))
        assertEquals(LoginField.OTHER, html("id" to "otpcode"))
    }

    @Test fun formlessUsernameRequiresAnUnambiguousPasswordSibling() {
        val username = TestField(LoginField.POSSIBLE_USERNAME, "login")
        val password = TestField(LoginField.PASSWORD, "login")
        fun canFill(vararg peers: TestField) =
            isFormlessLoginUsername(username, peers.toList(), TestField::role) { focused, peer ->
                focused.container == peer.container
            }

        assertTrue(canFill(username, password))
        assertFalse(canFill(username))
        assertFalse(canFill(username, password.copy(container = "other")))
        assertFalse(canFill(password, username))
        assertFalse(canFill(username, password, password.copy()))
        assertFalse(canFill(username, username.copy(), password))
    }

    @Test fun repeatedHttpsMetadataKeepsBothFieldsInTheSameForm() {
        val document = AutofillWebScope<String>().descend("document", "html", "example.com", "https")
        val form = document.descend("login-form", "form", "example.com", "https")
        val username = form.descend("username", "input", "EXAMPLE.COM.", "https")
        val password = form.descend("password", "input", "example.com", "https")

        assertEquals("document", username.document)
        assertEquals("login-form", username.form)
        assertEquals(username, password)
        assertEquals(form, form.descend("wrapper", "div", null, null))
        assertEquals("login-form", AutofillWebScope<String>()
            .descend("login-form", "form", "example.com", "https")
            .descend("password", "input", "example.com", "https").form)
    }

    @Test fun webFormBoundariesKeepDifferentOriginsFramesAndFormsSeparate() {
        val document = AutofillWebScope<String>().descend("document", "html", "example.com", "https")
        val form = document.descend("login-form", "form", null, null)

        for (separate in listOf(
            form.descend("foreign-field", "input", "other.example", "https"),
            form.descend("insecure-field", "input", "example.com", "http"),
            form.descend("unknown-scheme", "input", "example.com", null),
            form.descend("same-origin-frame", "iframe", "example.com", "https"),
            form.descend("nested-document", "html", "example.com", "https"),
        )) {
            assertFalse(form.document == separate.document)
            assertNull(separate.form)
        }
        val unknownFrame = form.descend("unknown-frame", "iframe", null, null)
        assertNull(unknownFrame.descend("child", "input", null, null).document)
        val otherForm = document.descend("other-form", "form", "example.com", "https")
        assertFalse(form.form == otherForm.form)
        val outsideForm = document.descend("unrelated-field", "input", "example.com", "https")
        assertFalse(outsideForm.document == form.document)
        assertNull(outsideForm.form)
    }

    private data class TestField(val role: LoginField, val container: String)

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
