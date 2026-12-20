package com.monekin.app

internal object YandexPayParser {
    data class Payment(
        val kind: Kind,
        val amountMinor: Long,
        val cardLastFour: String? = null,
        val savingsName: String? = null,
    ) {
        fun matchesTransfer(other: Payment?, elapsedMs: Long): Boolean {
            if (other == null || elapsedMs !in 0L..90_000L) return false
            if (savingsName == null || savingsName != other.savingsName || amountMinor != other.amountMinor) return false

            return when (kind) {
                Kind.SAVINGS_OUT -> other.kind == Kind.CARD_IN
                Kind.CARD_IN -> other.kind == Kind.SAVINGS_OUT
                else -> false
            }
        }
    }

    enum class Kind { PURCHASE, DEBIT, SAVINGS_OUT, CARD_IN }

    private const val PACKAGE = "com.yandex.bank"
    private const val SPACE = """[\s\p{Zs}]"""
    private const val AMOUNT = """(?:[0-9]{1,3}(?:\p{Zs}[0-9]{3})++|[0-9]++)(?:[.,][0-9]{1,2})?"""
    private const val CURRENCY = """(?:RUB|₽)"""
    private const val MONEY = """($AMOUNT)$SPACE*$CURRENCY"""
    private const val BALANCE = """[+\-−]?$SPACE*$AMOUNT$SPACE*$CURRENCY"""
    private const val NEXT_SENTENCE = """[.]$SPACE*"""
    private const val AVAILABLE = """(?:${NEXT_SENTENCE}Доступно:?$SPACE+$BALANCE)?"""
    private const val QUOTED_NAME = """("[^"\r\n]++"|“[^”\r\n]++”|„[^“”\r\n]++[“”]|«[^»\r\n]++»|'[^'\r\n]++'|‘[^’\r\n]++’)"""

    private val purchase = Regex(
        """Покупка$SPACE+на$SPACE+$MONEY(?:,$SPACE*карта$SPACE+[*•●xх]{1,4}([0-9]{4}))?""" +
            """(?:${NEXT_SENTENCE}К[еэ]шб[еэ]к:$SPACE*[+]?$AMOUNT$SPACE+балл(?:а|ов)?$SPACE+Плюса)?""" +
            """$AVAILABLE[.]?""",
        RegexOption.IGNORE_CASE,
    )
    private val debit = Regex("""Списано$SPACE+$MONEY$AVAILABLE[.]?""", RegexOption.IGNORE_CASE)

    private val savingsOutTitle = Regex(
        """[\-−]$SPACE*$MONEY$SPACE+с$SPACE+Сейва$SPACE+$QUOTED_NAME""",
        RegexOption.IGNORE_CASE,
    )
    private val savingsOutBody = Regex(
        """Перевод$SPACE+на$SPACE+карту$SPACE+Пэй""" +
            """(?:${NEXT_SENTENCE}Баланс$SPACE+накопительного$SPACE+сч[её]та:$SPACE*$BALANCE)?[.]?""",
        RegexOption.IGNORE_CASE,
    )
    private val cardInTitle = Regex(
        """[+]$SPACE*$MONEY$SPACE+на$SPACE+карту$SPACE+Пэй""",
        RegexOption.IGNORE_CASE,
    )
    private val cardInBody = Regex(
        """Пополнение$SPACE+с$SPACE+Сейва$SPACE+$QUOTED_NAME""" +
            """(?:${NEXT_SENTENCE}Баланс$SPACE+карты:$SPACE*$BALANCE)?[.]?""",
        RegexOption.IGNORE_CASE,
    )
    private val unsuccessful = Regex(
        """(?<!\p{L})(?:отклон[её]н[аоы]?|отмен[её]н[аоы]?|заблокирован[аоы]?|""" +
            """не$SPACE+(?:прош[её]л|прошл[аои]|выполнен[аоы]?|соверш[её]н[аоы]?)|""" +
            """недостаточно$SPACE+средств)(?!\p{L})""",
        RegexOption.IGNORE_CASE,
    )

    fun parse(packageName: String, fields: Map<String, String>): Payment? {
        if (packageName != PACKAGE || fields.values.any(unsuccessful::containsMatchIn)) return null

        val body = sequenceOf("android.bigText", "android.text")
            .mapNotNull { fields[it]?.trim() }
            .firstOrNull { it.isNotEmpty() } ?: return null

        purchase.matchEntire(body)?.let { match ->
            return payment(Kind.PURCHASE, match.groupValues[1], cardLastFour = match.groups[2]?.value)
        }
        debit.matchEntire(body)?.let { match ->
            return payment(Kind.DEBIT, match.groupValues[1])
        }

        val titles = sequenceOf("android.title", "android.title.big").mapNotNull { fields[it]?.trim() }
        if (savingsOutBody.matches(body)) {
            val title = titles.firstNotNullOfOrNull(savingsOutTitle::matchEntire) ?: return null
            return payment(Kind.SAVINGS_OUT, title.groupValues[1], quotedName = title.groupValues[2])
        }

        val incoming = cardInBody.matchEntire(body) ?: return null
        val title = titles.firstNotNullOfOrNull(cardInTitle::matchEntire) ?: return null
        return payment(Kind.CARD_IN, title.groupValues[1], quotedName = incoming.groupValues[1])
    }

    private fun payment(
        kind: Kind,
        amount: String,
        cardLastFour: String? = null,
        quotedName: String? = null,
    ): Payment? {
        val parts = amount.filterNot(Char::isWhitespace).split('.', ',')
        val kopecks = parts.getOrElse(1) { "" }.padEnd(2, '0')
        val amountMinor = (parts[0] + kopecks).toLongOrNull() ?: return null
        if (amountMinor <= 0) return null

        val savingsName = quotedName?.drop(1)?.dropLast(1)?.trim()
        if (savingsName != null && savingsName.isEmpty()) return null

        return Payment(kind, amountMinor, cardLastFour, savingsName)
    }
}
