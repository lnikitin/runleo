package io.github.lnikitin.asterleo

import io.github.lnikitin.asterleo.core.Service
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the build puts into the app. */
class BuildTest {
    @Test
    fun service() {
        val s = Service.read(BuildConfig.SERVICE)
        assertTrue(BuildConfig.SERVICE, s.store.startsWith("https://play.google.com/") && s.files.startsWith("https://github.com/"))
    }
}
