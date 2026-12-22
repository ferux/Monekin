package com.monekin.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class NotificationRedactorTest {
    @Test
    fun preservesBankingLabelsAndNumberShapeAcrossFields() {
        val fields = linkedMapOf(
            "android.title" to "Покупка по карте ••••4839",
            "android.text" to "82\u00A0735,60 ₽ в Марсианский Буфет\nБаланс: 8 047,09 RUB",
            "android.bigText" to "Дата: 26.09.2087 07:46",
        )

        assertEquals(
            linkedMapOf(
                "android.title" to "Покупка по карте ••••1234",
                "android.text" to "12\u00A0123,12 ₽ [redacted] [redacted] [redacted]\nБаланс: 1 123,12 RUB",
                "android.bigText" to "Дата: 12.12.1234 12:12",
            ),
            NotificationRedactor.redact(fields),
        )
    }

    @Test
    fun replacesUnicodeAndAsciiNumbersByPosition() {
        assertEquals("Amount: 123.12 AMD", redactText("Amount: ١٩٨.𝟡𝟘 AMD"))
        assertEquals("Amount: 123.12 AMD", redactText("Amount: 599.48 AMD"))
        assertEquals("Оплата 123.12RUB", redactText("Оплата 987.65RUB"))
        assertEquals("Վճարում: 1234 ֏", redactText("Վճարում: ９８７６ ֏"))
        assertEquals("Card: XXXX1234", redactText("Card: XXXX0948"))
    }

    @Test
    fun masksEachNonWhitespaceRunAfterUnicodeSeparators() {
        val separators = listOf("\u2028", "\u2029", "\u0085", "\u000B", "\u000C", "\u001C", "\u2003", "\u202F")
        for (separator in separators) {
            assertEquals(
                "Карта $separator••••1234. Оплата $separator[redacted] 123.12 RUB",
                redactText("Карта $separator••••9876. Оплата ${separator}Meridian 583.06 RUB"),
            )
        }
    }

    @Test
    fun remasksLegacyFieldsAndKeepsExistingMarkersAndFormatting() {
        val legacy = mapOf(
            "android.title" to "Карта \u2028••••9876",
            "android.text" to "Оплата 87,90 ₽. [redacted].[redacted]\nБаланс \u2029831.05RUB",
            "android.bigText" to "Карта\u0000••••9876\u200BMeridian",
        )
        val masked = mapOf(
            "android.title" to "Карта \u2028••••1234",
            "android.text" to "Оплата 12,12 ₽. [redacted].[redacted]\nБаланс \u2029123.12RUB",
            "android.bigText" to "Карта[redacted]••••1234[redacted][redacted]",
        )

        assertEquals(masked, NotificationRedactor.redact(legacy))
        assertEquals(masked, NotificationRedactor.redact(masked))
    }

    @Test
    fun hidesPrivateWordsAndIdentifiersEvenWhenTheyContainKnownLabels() {
        assertEquals(
            "Transfer to [redacted] [redacted] [redacted] [redacted] [redacted] [redacted] [redacted]",
            redactText(
                "Transfer to Jan Example2 Payment879 AMOUNT@example.test " +
                    "https://payment.example.test payment.example.test tel:+1-202-555-0143",
            ),
        )
    }

    @Test
    fun dropsEntireNotificationForSecurityCuesInAnyField() {
        val securityMessages = listOf(
            "432 987",
            "９８７６",
            "Your verification code is 983476",
            "Use O.T.P 983476",
            "Pass\u200Bword reset",
            "Pass\u0000word reset",
            "Sign\u2029in",
            "432\u0085987",
            "Confirm sign-in",
            "Реквизиты для входа",
            "Подтвердите оплату в приложении",
            "Никому не сообщайте 670813",
            "ПИН: 8726",
            "3-D Secure 81793",
            "Մուտքի հաստատման կոդը՝ 6849",
        )

        for (message in securityMessages) {
            val fields = mapOf("android.text" to "Payment: 85.94 USD", "android.bigText" to message)
            assertNull(message, NotificationRedactor.redact(fields))
        }
    }

    @Test
    fun filtersTheOzonPromotionWithoutHidingOtherNotifications() {
        val promo = mapOf(
            "android.title" to "Начислили вам морковки 🥕",
            "android.text" to "Потратьте их на билеты в Фортунате",
        )
        val debit = mapOf("android.title" to "Карта", "android.text" to "Списано 42,20 ₽")
        assertNull(NotificationRedactor.redact(promo, "ru.ozon.app.android"))
        assertNotNull(NotificationRedactor.redact(debit, "ru.ozon.app.android"))
        assertNotNull(NotificationRedactor.redact(promo, "test.other"))
    }

    @Test
    fun confirmationAndDebitStaySeparate() {
        val request = mapOf(
            "android.title" to "Подтвердите перевод на счет в другой банк",
            "android.text" to "Подтвердите перевод 430.00 ₽ через СБП",
        )
        assertNull(NotificationRedactor.redact(request, "com.yandex.bank"))
        val debit = mapOf("android.text" to "Списано 430.00 RUB. Доступно 900.84 RUB")
        assertEquals(
            "Списано 123.12 RUB. Доступно 123.12 RUB",
            NotificationRedactor.redact(debit, "com.yandex.bank")?.get("android.text"),
        )
    }

    @Test
    fun dropsBlankNotifications() {
        assertNull(NotificationRedactor.redact(emptyMap()))
        assertNull(NotificationRedactor.redact(mapOf("android.title" to " \t\n")))
        assertNull(NotificationRedactor.redact(mapOf("android.title" to "\u2028\u2029\u0085")))
    }

    private fun redactText(text: String): String? =
        NotificationRedactor.redact(mapOf("android.text" to text))?.get("android.text")
}
