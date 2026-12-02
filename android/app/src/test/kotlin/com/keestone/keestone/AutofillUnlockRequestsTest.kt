package com.keestone.keestone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AutofillUnlockRequestsTest {
    @Test fun returnsUnlockOutcomeExactlyOnceToTheMatchingRequest() {
        val first = newAutofillRequestIdentity()
        val second = newAutofillRequestIdentity()
        val outcomes = mutableListOf<Pair<String, Boolean>>()
        try {
            AutofillUnlockRequests.register(first) { outcomes.add(first to it) }
            AutofillUnlockRequests.register(second) { outcomes.add(second to it) }

            assertFalse(AutofillUnlockRequests.complete("unknown", true))
            assertTrue(AutofillUnlockRequests.complete(second, true))
            assertTrue(AutofillUnlockRequests.complete(first, false))
            assertFalse(AutofillUnlockRequests.complete(second, false))
            assertEquals(listOf(second to true, first to false), outcomes)
        } finally {
            AutofillUnlockRequests.remove(first)
            AutofillUnlockRequests.remove(second)
        }
    }

    @Test fun onlyManualRequestsAcceptAnExplicitSelection() {
        val token = newAutofillRequestIdentity()
        val results = mutableListOf<String?>()
        val selection = AutofillSelection("example.com", username = true, password = false)
        try {
            AutofillUnlockRequests.registerSelection(token, selection) { results.add(it) }
            assertEquals(selection, AutofillUnlockRequests.selection(token))
            assertFalse(AutofillUnlockRequests.complete(token, true))
            assertTrue(AutofillUnlockRequests.complete(token, true, "entry-id"))
            assertFalse(AutofillUnlockRequests.complete(token, true, "other-entry"))
            assertEquals(listOf("entry-id"), results)
        } finally {
            AutofillUnlockRequests.remove(token)
        }
    }

    @Test fun aDestroyedRequestCannotCompleteLater() {
        val token = newAutofillRequestIdentity()
        AutofillUnlockRequests.register(token) { error("Destroyed request completed") }
        AutofillUnlockRequests.remove(token)

        assertFalse(AutofillUnlockRequests.contains(token))
        assertFalse(AutofillUnlockRequests.complete(token, true))
    }
}
