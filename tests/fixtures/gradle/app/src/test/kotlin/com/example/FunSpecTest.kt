package com.example

import io.kotest.core.spec.style.FunSpec
import io.kotest.matchers.shouldBe

class FunSpecTest : FunSpec({
    test("top passes") { 1 shouldBe 1 }
    test("top fails") { 1 shouldBe 2 }
    context("a context") {
        test("nested passes") { 1 shouldBe 1 }
        context("deeper") {
            test("deep fails") { "a" shouldBe "b" }
        }
    }
    xtest("disabled") { }
})

class DotSpec : FunSpec({
    context("ver 1.2 ctx") {
        test("handles 1.5 dots") { }
        test("other") { }
    }
})
