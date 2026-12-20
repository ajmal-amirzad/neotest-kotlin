package com.example

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.Ignore

class KtTest {
    @Test
    fun ktPasses() { assertEquals(1, 1) }

    @Test
    fun ktFails() { assertEquals(1, 2) }

    @Ignore
    @Test
    fun ktSkipped() {}
}
