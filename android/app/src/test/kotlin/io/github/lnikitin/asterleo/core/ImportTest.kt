package io.github.lnikitin.asterleo.core

import java.net.HttpURLConnection
import java.net.URI
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assume.assumeTrue
import org.junit.Test

/** Against the stand-in for Microsoft: ASTERLEO_TEST_MICROSOFT=http://127.0.0.1:18083, see server/tests/fake_microsoft.py. */
class ImportTest {
    @Test
    fun readsEverything() {
        val address = System.getenv("ASTERLEO_TEST_MICROSOFT")
        assumeTrue(address != null)
        val microsoft = MicrosoftToDo(TodoAccess("client", "common"), address, "$address/v1.0")
        val verifier = Api.secret()
        val page = URI(microsoft.signInUrl("state", verifier)).toURL().openConnection() as HttpURLConnection
        page.instanceFollowRedirects = false
        assertEquals("asterleo://import?code=expand&state=state", page.getHeaderField("Location"))
        assertThrows(ImportException.Refused::class.java) { microsoft.token("expand", Api.secret()) }
        for (code in listOf("expand", "plain")) {
            val seen = ArrayList<Int>()
            val lists = microsoft.read(microsoft.token(code, verifier)) { done, all, _ -> seen += done; assertEquals(20, all) }
            assertEquals((0..20).toList(), seen)
            val data = MicrosoftToDo.convert(lists, "home")
            assertEquals(18, data.rows.getValue(Table.LISTS).size)
            assertEquals(18 + 230 + 15, data.rows.getValue(Table.TASKS).size)
            assertEquals(2, data.rows.getValue(Table.STEPS).size)
        }
        assertThrows(ImportException.Refused::class.java) { microsoft.read("old") }
    }
}
