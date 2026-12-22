package com.monekin.app

import com.monekin.app.PurchaseMessageParser.Result
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class PurchaseMessageParserTest {
    @Test
    fun parsesRussianPurchaseSmsWithOrWithoutKopecks() {
        assertEquals(
            Result(1_489_050, "0042", "Hotel Test"),
            PurchaseMessageParser.parse("Покупка, счет карты *0042. 14890,50 ₽. Hotel Test. Доступно 907,10 ₽"),
        )
        assertEquals(
            Result(81_200, "6230", "IP CAFE"),
            PurchaseMessageParser.parse("Покупка, счёт карты *6230. 812 ₽. IP CAFE. Доступно 9102,65 ₽"),
        )
    }

    @Test
    fun keepsInternalMerchantPeriodsAndAcceptsWrappedText() {
        val text = "Покупка, счёт карты *0042\r\n14\u202f890.50 RUB\nHotel Test Ltd. North\nДоступно 907,10 ₽"

        assertEquals(Result(1_489_050, "0042", "Hotel Test Ltd. North"), PurchaseMessageParser.parse(text))
    }

    @Test
    fun reusesYandexPayPurchaseAndDebitTemplates() {
        assertEquals(
            Result(28_340, "0042", null),
            PurchaseMessageParser.parse("Покупка на 283.40 RUB, карта *0042. Доступно 900.12 RUB"),
        )
        assertEquals(
            Result(43_000, null, null, debit = true),
            PurchaseMessageParser.parse("Списано 430.00 RUB. Доступно 100.00 RUB"),
        )
        assertNull(PurchaseMessageParser.parse("Пополнение с Сейва «Мой запас». Баланс карты: 25000 ₽"))
    }

    @Test
    fun rejectsBalanceOnlyAndMalformedSms() {
        val rejected = listOf(
            "Доступно 907,10 ₽",
            "Покупка, счёт карты *0042. Hotel Test. Доступно 907,10 ₽",
            "Покупка, счёт карты *0042. 14890,501 ₽. Hotel Test. Доступно 907,10 ₽",
            "Покупка, счёт карты *0042. 14890,50 USD. Hotel Test. Доступно 907,10 ₽",
            "Покупка, счёт карты *00422. 14890,50 ₽. Hotel Test. Доступно 907,10 ₽",
            "Покупка, счёт карты *0042. 14890,50 ₽. Доступно 907,10 ₽",
            "Покупка, счёт карты *0042. 14890,50 ₽. Hotel Test",
        )

        for (text in rejected) {
            assertNull(text, PurchaseMessageParser.parse(text))
        }
    }

    @Test
    fun rejectsRequestsErrorsAndMultipleTransactions() {
        val sms = "Покупка, счёт карты *0042. 14890,50 ₽. Hotel Test. Доступно 907,10 ₽"
        val anotherSms = "Покупка, счёт карты *6230. 812 ₽. IP CAFE. Доступно 9102,65 ₽"
        val withoutBalance = sms.substringBefore("Доступно")
        val rejected = listOf(
            "Подтвердите покупку на 283.40 RUB",
            "Покупка на 283.40 RUB, карта *0042. Подтвердите операцию",
            "Покупка, счёт карты *0042. 14890,50 ₽. Операция отклонена. Доступно 907,10 ₽",
            "Покупка, счёт карты *0042. 14890,50 ₽. Hotel Test. Недостаточно средств. Доступно 907,10 ₽",
            "$sms\n$anotherSms",
            "$withoutBalance\n$anotherSms",
            "$sms\nСписано 430.00 RUB",
        )

        for (text in rejected) {
            assertNull(text, PurchaseMessageParser.parse(text))
        }
    }

    @Test
    fun amountMinorUsesExactPositiveLongMinorUnits() {
        assertEquals(1L, PurchaseMessageParser.amountMinor("0,01"))
        assertEquals(81_200L, PurchaseMessageParser.amountMinor("812"))
        assertEquals(1_489_050L, PurchaseMessageParser.amountMinor("14\u202f890,5"))
        assertEquals(1_489_050L, PurchaseMessageParser.amountMinor("14 890.50"))
        assertEquals(Long.MAX_VALUE, PurchaseMessageParser.amountMinor("92233720368547758.07"))

        for (raw in listOf("0,00", "-812", "+812", "812 ₽", "81 2", "8,120", "92233720368547758.08")) {
            assertNull(raw, PurchaseMessageParser.amountMinor(raw))
        }
    }
}
