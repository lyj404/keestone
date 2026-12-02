package com.keestone.keestone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AutofillMatchRulesTest {
    private val packageName = "app.android.twitch.tv"
    private val domain = "login.example.com"

    @Test fun verifiedWebViewFallsBackToAnExactPackageBinding() {
        assertEquals(listOf(packageName), matches(AutofillWebTrustResult.VERIFIED_APP, emptyList(), listOf(packageName)))
        assertTrue(matches(AutofillWebTrustResult.VERIFIED_APP, emptyList(), listOf("$packageName.other")).isEmpty())
    }

    @Test fun verifiedWebViewPrefersWebsiteMatchesToPackageBindings() {
        assertEquals(listOf(domain), matches(AutofillWebTrustResult.VERIFIED_APP, listOf(domain), listOf(packageName)))
    }

    @Test fun trustedBrowserUsesOnlyDomainMatches() {
        assertEquals(listOf(domain), matches(AutofillWebTrustResult.TRUSTED_BROWSER, listOf(domain), listOf(packageName)))
        assertTrue(matches(AutofillWebTrustResult.TRUSTED_BROWSER, emptyList(), listOf(packageName)).isEmpty())
    }

    @Test fun unverifiedWebViewCannotQueryEitherBinding() {
        val result = selectAutofillMatches<String>(domain, AutofillWebTrustResult.UNVERIFIED) {
            error("An unverified WebView must not query credentials")
        }
        assertTrue(result.isEmpty())
    }

    @Test fun nativeFieldsStillUsePackageBindings() {
        assertEquals(listOf(packageName), selectAutofillMatches(null, AutofillWebTrustResult.UNVERIFIED) { host ->
            assertEquals(null, host)
            listOf(packageName)
        })
    }

    private fun matches(trust: AutofillWebTrustResult, domains: List<String>, packages: List<String>): List<String> =
        selectAutofillMatches(domain, trust) { host ->
            val tokens = if (host == null) packages else domains
            tokens.filter { matchesAutofillTarget(it, packageName, host) }
        }
}
