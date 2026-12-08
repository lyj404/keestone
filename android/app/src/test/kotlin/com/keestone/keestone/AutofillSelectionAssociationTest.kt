package com.keestone.keestone

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AutofillSelectionAssociationTest {
    @Test fun nativeTargetsCarryTheirActualPackage() {
        assertEquals("tv.twitch.android.app", autofillAssociationPackage("tv.twitch.android.app", null, false))
    }

    @Test fun websiteTargetsNeverAssociateTheirBrowserPackage() {
        assertNull(autofillAssociationPackage("com.android.chrome", "example.com", true))
        assertNull(autofillAssociationPackage("com.android.chrome", null, true))
        assertNull(autofillAssociationPackage("com.example.webview", "example.com", false))
    }

    @Test fun selectionMetadataKeepsTheLabelSeparateFromThePackage() {
        val selection = AutofillSelection("Display label", true, true, "com.example.app")
        val token = "association-metadata-test"
        try {
            AutofillUnlockRequests.registerSelection(token, selection) {}
            assertEquals("Display label", AutofillUnlockRequests.selection(token)?.targetLabel)
            assertEquals("com.example.app", AutofillUnlockRequests.selection(token)?.associationPackage)
        } finally {
            AutofillUnlockRequests.remove(token)
        }
    }
}
