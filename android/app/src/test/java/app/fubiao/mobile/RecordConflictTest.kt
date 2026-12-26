package app.fubiao.mobile

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RecordConflictTest {
    private fun edit(id: String, body: JSONObject) = Pending(id, "record-id", "record", body, "")

    @Test fun latestEditKeepsOverlappingFieldsAndEarlierEditKeepsItsOwnFields() {
        val failed = edit("A1", json("method" to "PATCH", "body" to json(
            "base_version" to 1, "body_text" to "old", "note" to "earlier note"
        )))
        val later = edit("C2", json("base_version" to 2, "body_text" to "new"))
        val patches = recordConflictPatches(listOf(failed, later), 3)

        assertFalse(patches.getValue("A1").has("body_text"))
        assertEquals("earlier note", patches.getValue("A1").getString("note"))
        assertEquals("new", patches.getValue("C2").getString("body_text"))
        assertEquals(listOf(3L, 3L), patches.values.map { it.getLong("base_version") })
        assertEquals("old", failed.payload.getJSONObject("body").getString("body_text"))
    }

    @Test fun fullySupersededEditDisappearsAndExplicitClearsSurvive() {
        val first = edit("A1", json("base_version" to 1, "body_text" to "old", "read_paragraph_id" to "p1"))
        val later = edit("C2", json("base_version" to 2, "body_text" to "", "read_paragraph_id" to JSONObject.NULL))
        val patches = recordConflictPatches(listOf(first, later), 2)

        assertEquals(setOf("C2"), patches.keys)
        val patch = patches.getValue("C2")
        assertEquals("", patch.getString("body_text"))
        assertTrue(patch.has("read_paragraph_id") && patch.isNull("read_paragraph_id"))
    }
}
