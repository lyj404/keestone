package com.keestone.keestone

import org.junit.Assert.assertEquals
import org.junit.Test

class AutofillInlinePlanTest {
    @Test fun oneSlotGoesToAMatchingCredential() {
        assertEquals(AutofillInlinePlan(1, null), planAutofillInline(1, 2))
    }

    @Test fun oneSlotGoesToThePickerWithoutAFocusedMatch() {
        assertEquals(AutofillInlinePlan(0, 0), planAutofillInline(1, 0))
    }

    @Test fun multipleSlotsLeaveRoomForThePicker() {
        assertEquals(AutofillInlinePlan(2, 2), planAutofillInline(3, 10))
        assertEquals(AutofillInlinePlan(1, 1), planAutofillInline(3, 1))
    }

    @Test fun noInlineSlotsLeavesSuggestionsToTheMenu() {
        assertEquals(AutofillInlinePlan(0, null), planAutofillInline(0, 2))
    }
}
