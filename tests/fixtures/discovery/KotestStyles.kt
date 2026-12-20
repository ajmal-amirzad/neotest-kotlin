package com.example.kotest

import io.kotest.core.spec.style.*

class Fun : FunSpec({
    test("a test") {}
    context("a context") {
        test("nested") {}
        xtest("disabled") {}
        test("configured").config(enabled = false) {}
    }
})

class Describe : DescribeSpec({
    describe("thing") {
        it("works") {}
        context("ctx") {
            it("deep") {}
        }
    }
})

class Behavior : BehaviorSpec({
    given("g") {
        `when`("w") {
            then("t") {}
        }
        When("W") {
            Then("T") {}
        }
    }
})

class Strings : StringSpec({
    "plain string test" {}
    "configured string".config(enabled = true) {}
})

class Free : FreeSpec({
    "outer" - {
        "inner" - {
            "leaf" {}
        }
    }
})

class Word : WordSpec({
    "a word" should {
        "do it" {}
    }
    "b word" When {
        "c" should {
            "leaf" {}
        }
    }
})

class Should : ShouldSpec({
    should("top") {}
    context("ctx") {
        should("in ctx") {}
    }
})

class Expect : ExpectSpec({
    context("ctx") {
        expect("e") {}
    }
})

class Feature : FeatureSpec({
    feature("f") {
        scenario("s") {}
    }
})

class InitBlock : FunSpec() {
    init {
        test("from init") {}
    }
}

class Annotated : AnnotationSpec() {
    @Test
    fun annotatedTest() {}
}

class Interpolated : FunSpec({
    val n = 1
    listOf("a", "b").forEach { x ->
        test("dynamic $x") {}
    }
    test("expr ${n + 1} end") {}
    test("escaped \$x and \"quotes\"") {}
})

abstract class MyBaseSpec(body: FunSpec.() -> Unit) : FunSpec(body)

class CustomBase : MyBaseSpec({
    test("custom base") {}
})

class Assertions : FunSpec({
    test("uses withClue") {
        withClue("not a test") { }
    }
})
