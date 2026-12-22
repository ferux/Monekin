package com.monekin.app

import com.monekin.app.YandexPayParser.Kind
import com.monekin.app.YandexPayParser.Payment
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class YandexPayParserTest {
    @Test
    fun purchaseUsesSpentAmountAndPreservesLeadingZeroesInCardSuffix() {
        assertEquals(
            Payment(Kind.PURCHASE, 28340, cardLastFour = "0042"),
            parse("Транспорт", "Покупка на 283.40 RUB, карта *0042. Кешбэк: +8 баллов Плюса. Доступно 900.12 RUB"),
        )
        assertEquals(
            Payment(Kind.PURCHASE, 28340, cardLastFour = "0042"),
            parse("Транспорт", "Покупка на 283.40 RUB, карта *0042. Доступно 900.12 RUB"),
        )
    }

    @Test
    fun genericDebitUsesSpentAmount() {
        assertEquals(
            Payment(Kind.DEBIT, 43000),
            parse("Карта Пэй", "Списано 430.00 RUB. Доступно 100.00 RUB"),
        )
    }

    @Test
    fun parsesBothLegsOfASavingsTransfer() {
        assertEquals(
            Payment(Kind.SAVINGS_OUT, 95000, savingsName = "Мой запас"),
            parse("−950 ₽ с Сейва \"Мой запас\"", "Перевод на карту Пэй. Баланс накопительного счёта: 15000,88 ₽"),
        )
        assertEquals(
            Payment(Kind.CARD_IN, 95000, savingsName = "Мой запас"),
            parse("+950 ₽ на карту Пэй", "Пополнение с Сейва \"Мой запас\". Баланс карты: 25000 ₽"),
        )
    }

    @Test
    fun pairsOnlyOppositeLegsFromTheSameSavingsAccountWithinNinetySeconds() {
        val debit = Payment(Kind.SAVINGS_OUT, 95000, savingsName = "Запас")
        val credit = Payment(Kind.CARD_IN, 95000, savingsName = "Запас")

        assertTrue(debit.matchesTransfer(credit, 0))
        assertTrue(credit.matchesTransfer(debit, 90_000))
        assertFalse(debit.matchesTransfer(credit, 90_001))
        assertFalse(debit.matchesTransfer(credit.copy(amountMinor = 95001), 100))
        assertFalse(debit.matchesTransfer(credit.copy(savingsName = "Другая цель"), 100))
        assertFalse(debit.matchesTransfer(debit, 100))
        assertFalse(debit.matchesTransfer(null, 100))
    }

    @Test
    fun acceptsCommonSpacingDecimalsMinusAndQuotes() {
        val expected = Payment(Kind.SAVINGS_OUT, 195050, savingsName = "Мой запас")

        assertEquals(expected, parse("-1 950,5 ₽ с Сейва «Мой запас»", "Перевод на карту Пэй"))
        assertEquals(expected, parse("−1\u00a0950.50 RUB с Сейва “Мой запас”", "Перевод на карту Пэй."))
        assertEquals(expected, parse("−1\u2009950.50 ₽ с Сейва „Мой запас“", "Перевод на карту Пэй"))
        assertEquals(expected, parse("−1\u202f950,50 ₽ с Сейва ‘Мой запас’", "Перевод на карту Пэй"))
    }

    @Test
    fun readsExpandedBodyFirstAndUsesExpandedTitleWhenNeeded() {
        val fields = mapOf(
            "android.title" to "Карта Пэй",
            "android.title.big" to "+950 ₽ на карту Пэй",
            "android.text" to "Списано 430.00 RUB",
            "android.bigText" to "Пополнение с Сейва «Мой запас»",
        )

        assertEquals(Payment(Kind.CARD_IN, 95000, savingsName = "Мой запас"), YandexPayParser.parse(PACKAGE, fields))
        assertEquals(Payment(Kind.DEBIT, 43000), YandexPayParser.parse(PACKAGE, fields + ("android.bigText" to " ")))
    }

    @Test
    fun ignoresOtherAppsAndNonTransactionNotifications() {
        assertNull(YandexPayParser.parse("com.example.bank", mapOf("android.text" to "Списано 430.00 RUB")))

        val nonTransactions = listOf(
            "Подтвердите покупку на 283.40 RUB",
            "Покупка на 283.40 RUB. Подтвердите операцию",
            "Покупка на 283.40 RUB отклонена",
            "Доступно 900.12 RUB",
            "Условия по карте изменились",
        )
        for (body in nonTransactions) {
            assertNull(body, parse("Карта Пэй", body))
        }
    }

    @Test
    fun unsuccessfulStatusInTitleOverridesTransactionDetailsInBody() {
        val body = "Покупка на 283.40 RUB, карта *0042. Доступно 900.12 RUB"
        val titles = listOf("Покупка отклонена", "Операция отменена", "Карта заблокирована")

        for (title in titles) {
            assertNull(title, parse(title, body))
        }
    }

    @Test
    fun rejectsMalformedAmountsAndMismatchedTransferDirections() {
        for (amount in listOf("0.00 RUB", "28,340 RUB", "2 83 RUB", "2.83 USD", "-283.40 RUB", "92233720368547758.08 RUB")) {
            assertNull(amount, parse("Карта Пэй", "Списано $amount. Доступно 100.00 RUB"))
        }

        assertNull(parse("+950 ₽ на карту Пэй", "Перевод на карту Пэй"))
        assertNull(parse("−950 ₽ с Сейва « »", "Перевод на карту Пэй"))
        assertNull(parse("−950 ₽ с Сейва Мой запас", "Перевод на карту Пэй"))
    }

    private fun parse(title: String, body: String): Payment? =
        YandexPayParser.parse(PACKAGE, mapOf("android.title" to title, "android.text" to body))

    private companion object {
        const val PACKAGE = "com.yandex.bank"
    }
}
