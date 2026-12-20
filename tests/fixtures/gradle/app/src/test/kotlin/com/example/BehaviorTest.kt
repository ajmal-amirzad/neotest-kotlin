package com.example

import io.kotest.core.spec.style.BehaviorSpec
import io.kotest.matchers.shouldBe

class BehaviorTest : BehaviorSpec({
    given("a broomstick") {
        `when`("I sit on it") {
            then("I should be able to fly") { 1 shouldBe 1 }
        }
        When("I throw it away") {
            Then("it should come back") { 1 shouldBe 2 }
        }
    }
})
