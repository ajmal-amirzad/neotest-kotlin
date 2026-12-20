package com.example

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.DisplayName
import org.junit.jupiter.api.Nested
import org.junit.jupiter.api.Test
import org.junit.jupiter.params.ParameterizedTest
import org.junit.jupiter.params.provider.ValueSource

class CalcTest {
    @Test
    fun adds() {
        assertEquals(2, 1 + 1)
    }

    @Test
    fun `fails with backticks`() {
        assertEquals(3, 1 + 1, "math is broken")
    }

    @Test
    @DisplayName("custom display name")
    fun displayNamed() {}

    @ParameterizedTest
    @ValueSource(ints = [1, 2, 3])
    fun param(x: Int) {
        assertEquals(true, x < 3)
    }

    @Nested
    inner class Inner {
        @Test
        fun innerPasses() {}

        @Nested
        inner class Deeper {
            @Test
            fun deepFails() { throw IllegalStateException("boom") }
        }
    }
}
