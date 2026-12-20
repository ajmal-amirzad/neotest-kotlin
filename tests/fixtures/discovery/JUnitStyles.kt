package com.example.junit

import org.junit.jupiter.api.DisplayName
import org.junit.jupiter.api.Nested
import org.junit.jupiter.api.RepeatedTest
import org.junit.jupiter.api.TestFactory
import org.junit.jupiter.params.ParameterizedTest
import org.junit.jupiter.api.Test as JupiterTest
import kotlin.test.Test

class KotlinTestClass {
    @Test
    fun plain() {}

    @Test
    fun `name with spaces`() {}

    fun helper() {}
}

class JupiterClass {
    @JupiterTest
    fun aliased() {}

    @org.junit.jupiter.api.Test
    fun fullyQualified() {}

    @ParameterizedTest
    fun parameterized(x: Int) {}

    @RepeatedTest(3)
    fun repeated() {}

    @TestFactory
    fun factory() = listOf<Any>()

    @Test
    @DisplayName("pretty name")
    fun ugly() {}

    @Nested
    inner class Inner {
        @Test
        fun inInner() {}

        @Nested
        inner class Deeper {
            @Test
            fun inDeeper() {}
        }
    }
}

abstract class AbstractBase {
    @Test
    fun inherited() {}
}

interface TestContract {
    @Test
    fun contract() {}
}

class NoTestsHere {
    fun notATest() {}
}
