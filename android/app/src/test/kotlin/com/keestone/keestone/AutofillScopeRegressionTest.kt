package com.keestone.keestone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AutofillScopeRegressionTest {
    private val document = Any()
    private val container = Any()
    private val origin = AutofillWebScope(document, "example.com", "https")
    private data class Field(
        val id: String,
        val role: LoginField,
        val scope: AutofillWebScope<Any>,
        val parent: Any?,
    )
    private val username = Field("username", LoginField.POSSIBLE_USERNAME, origin, container)
    private val password = Field("password", LoginField.PASSWORD, origin, container)

    @Test fun unavailableSnapshotOffersUnlockForWeakNativeUsername() {
        assertTrue(canOfferAutofill(true, false, false, snapshotAvailable = false))
        assertFalse(canOfferAutofill(true, false, false, snapshotAvailable = true))
        assertTrue(canOfferAutofill(true, false, true, snapshotAvailable = true))
        assertTrue(canOfferAutofill(true, true, false, snapshotAvailable = true))
        assertTrue(canOfferAutofill(false, false, false, snapshotAvailable = false))
    }

    @Test fun searchAndOtpNeverBecomeWeakNativeLoginTargets() {
        for (resource in listOf("search", "search_box", "otp", "verification_code")) {
            val role = classifyLoginField(null, emptyMap(), emptyList(), LoginField.POSSIBLE_USERNAME, resource)
            assertEquals(LoginField.OTHER, role)
            assertFalse(isStandaloneNativeUsername(role, web = false, scopeSize = 1))
        }
        val role = classifyLoginField(null, emptyMap(), listOf("smsOTPCode"), LoginField.POSSIBLE_USERNAME, null)
        assertEquals(LoginField.OTHER, role)
        assertFalse(isStandaloneNativeUsername(role, web = false, scopeSize = 1))
    }

    @Test fun eitherFocusSelectsBothFormlessLoginFields() {
        for (accountRole in listOf(LoginField.POSSIBLE_USERNAME, LoginField.LOGIN_IDENTIFIER, LoginField.USERNAME)) {
            val account = username.copy(role = accountRole)
            for (focus in listOf(account, password)) {
                val selected = select(focus, listOf(account, password))
                assertEquals(listOf("username", "password"), selected.map { it.id })
                assertEquals("username", selectLoginUsername(selected, Field::role)?.id)
                assertEquals("password", selected.single { it.role == LoginField.PASSWORD }.id)
            }
        }
    }

    @Test fun differentDocumentsOriginsFormsAndParentsStaySeparate() {
        val alternatives = listOf(
            password.copy(scope = origin.copy(document = Any())),
            password.copy(scope = origin.copy(host = "other.example")),
            password.copy(scope = origin.copy(scheme = "http")),
            password.copy(scope = origin.copy(form = Any())),
            password.copy(parent = Any()),
            password.copy(parent = null),
        )
        for (other in alternatives) {
            for (focus in listOf(username, other)) {
                assertEquals(listOf(focus), select(focus, listOf(username, other)))
            }
        }
    }

    @Test fun incompleteAndAmbiguousFormlessLoginsStaySingleField() {
        val cases = listOf(
            listOf(username),
            listOf(password),
            listOf(username, password, password.copy(id = "second-password")),
            listOf(username, username.copy(id = "second-username"), password),
            listOf(username.copy(role = LoginField.USERNAME), username, password),
            listOf(password, username),
        )
        for (fields in cases) {
            for (focus in fields) assertEquals(listOf(focus), select(focus, fields))
        }
    }

    @Test fun missingOriginOrContainerCannotPairFields() {
        for (scope in listOf(origin.copy(document = null), origin.copy(host = null), origin.copy(scheme = "http"))) {
            val account = username.copy(scope = scope)
            val secret = password.copy(scope = scope)
            assertEquals(listOf(account), select(account, listOf(account, secret)))
        }
        val fields = listOf(username.copy(parent = null), password.copy(parent = null))
        for (focus in fields) assertEquals(listOf(focus), select(focus, fields))
    }

    @Test fun unrelatedFieldsCannotAcquireTheLoginPair() {
        val other = username.copy(id = "search", role = LoginField.OTHER)
        assertEquals(listOf(other), select(other, listOf(username, password, other)))
    }

    private fun select(focused: Field, fields: List<Field>) =
        selectFormlessLoginScope(focused, fields, Field::role, Field::scope, Field::parent)
}
