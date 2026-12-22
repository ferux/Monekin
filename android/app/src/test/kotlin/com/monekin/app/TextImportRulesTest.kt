package com.monekin.app

import com.monekin.app.PurchaseMessageParser.Result
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test

class TextImportRulesTest {
    @Test
    fun supportsBothNamedGroupSyntaxesAndFindsCaseInsensitiveMatches() {
        val javaRule = TextImportRules(listOf(
            """paid (?<amount>[\d\p{Zs},.]+) (?<currency>[A-Z]+) (?<card>\*?\d{4}) at (?<merchant>.+)""",
        ))
        val pythonRule = TextImportRules(listOf(
            """paid (?P<amount>\d+) (?P<currency>[A-Z]+)""",
        ))

        assertEquals(Result(123450, "0042", "Example Store", "EUR"),
            javaRule.testRule("Example: PAID 1 234,5 eur *0042 AT Example Store  "))
        assertEquals(Result(1200, null, null, "USD"), pythonRule.testRule("Example: Paid 12 usd."))
    }

    @Test
    fun convertsCurrenciesAndValidatesAmountsExactly() {
        val rules = TextImportRules(listOf("""^(?<amount>[^|]+)\|(?<currency>.+)$"""))

        for ((symbol, currency) in mapOf("₽" to "RUB", "$" to "USD", "€" to "EUR", "֏" to "AMD", "rur" to "RUB")) {
            assertEquals(Result(125, null, null, currency), rules.testRule("1.25|$symbol"))
        }
        assertEquals(Result(Long.MAX_VALUE, null, null, "USD"), rules.testRule("92233720368547758.07|USD"))
        for (invalid in listOf("0|USD", "-1|USD", "1.001|USD", "1 00|USD", "92233720368547758.08|USD", "1|ZZZ")) {
            assertNull(invalid, rules.testRule(invalid))
        }
    }

    @Test
    fun validatesOptionalFieldsAndCapsMerchant() {
        val rules = TextImportRules(listOf(
            """paid (?<amount>\d+) (?<currency>[A-Z]+)(?: (?<card>[^|]+)\|(?<merchant>.+))?$""",
        ))

        assertEquals(Result(1200, null, null, "USD"), rules.testRule("Paid 12 USD"))
        assertEquals(Result(1200, "0042", "A".repeat(120), "USD"),
            rules.testRule("Paid 12 USD **0042| " + "A".repeat(130)))
        assertNull(rules.testRule("Paid 12 USD 12345|Example Store"))
        assertNull(rules.testRule("Paid 12 USD 0042|Example\tStore"))
    }

    @Test
    fun rejectsInvalidUnsupportedAndOverLimitRules() {
        val valid = """(?<amount>\d+) (?<currency>[A-Z]{3})"""
        val invalid = listOf(
            """(?<amount>\d+)""",
            """(?<amount>\d+) (?<curency>[A-Z]{3})""",
            valid + """ (?<merchent>.+)""",
            """(?=paid)""" + valid,
            valid + """ \1""",
            "a".repeat(513),
        )
        for (expression in invalid) {
            assertThrows(IllegalArgumentException::class.java) { TextImportRules(listOf(expression)) }
        }
        assertThrows(IllegalArgumentException::class.java) { TextImportRules(List(21) { valid }) }
    }

    @Test
    fun rejectsAmbiguitySensitiveSamplesAndFailedPayments() {
        val rules = TextImportRules(listOf("""paid (?<amount>\d+) (?<currency>[A-Z]{3})"""))
        val invalid = listOf(
            "Paid 12 USD. Paid 34 USD.",
            "Paid 12 USD. OTP 123456.",
            "Paid 12 USD. Log in to continue.",
            "Paid 12 USD. Подтвердите операцию.",
            "Paid 12 USD. Payment declined.",
            "Paid 12 USD. Операция не прошла.",
            "Paid 12 USD [redacted]",
            """{"package":"example.bank","fields":{"android.text":"Paid 12 USD"}}""",
            """[{"package":"example.bank","fields":{"android.text":"Paid 12 USD"}}]""",
            "Paid 12 USD. " + "A".repeat(2048),
        )
        for (message in invalid) {
            assertNull(message, rules.parse(message))
            assertNull(message, rules.parseNotification(message))
            assertNull(message, rules.testRule(message))
        }
    }

    @Test
    fun honorsRuleOrderAndUsesFallbackOnlyWhereRequested() {
        val rules = TextImportRules(listOf(
            """paid (?<amount>\d+) (?<currency>[A-Z]{3})""",
            """paid \d+ [A-Z]{3}, fee (?<amount>\d+) (?<currency>[A-Z]{3})""",
        ))
        val testRule = TextImportRules(listOf("""paid (?<amount>\d+) (?<currency>[A-Z]{3})"""))
        val sms = "Покупка, счёт карты *0042. 20 ₽. Магазин. Доступно 900 ₽."
        val pay = "Покупка на 20 RUB, карта *0042. Доступно 900 RUB"

        assertEquals(1200L, rules.parse("Paid 12 USD, fee 3 USD")?.amountMinor)
        assertEquals(Result(2000, "0042", "Магазин"), rules.parseNotification(sms))
        assertEquals(Result(2000, "0042", null), rules.parse(pay))
        assertNull(rules.parseNotification(pay))
        assertNull(testRule.testRule(sms))
    }
}
