package com.monekin.app

internal object PurchaseMessageParser {
    data class Result(
        val amountMinor: Long,
        val cardLastFour: String?,
        val merchant: String?,
        val currency: String = "RUB",
        val debit: Boolean = false,
    )

    private const val SPACE = """[\s\p{Zs}]"""
    private const val AMOUNT = """(?:[0-9]{1,3}(?:\p{Zs}[0-9]{3})++|[0-9]++)(?:[.,][0-9]{1,2})?"""
    private const val CURRENCY = """(?:₽|RUB)"""
    private const val SEPARATOR = """[\p{Zs}\t]*+[.\r\n]$SPACE*+"""

    private val purchaseHeader = Regex(
        """Покупка,$SPACE*+сч[её]т$SPACE++карты$SPACE++[*•●xх]{1,4}([0-9]{4})$SEPARATOR""" +
            """($AMOUNT)$SPACE*+$CURRENCY$SEPARATOR""",
        RegexOption.IGNORE_CASE,
    )
    private val balanceLabel = Regex("""(?<![\p{L}\p{N}])Доступно(?=[:\s\p{Zs}])""", RegexOption.IGNORE_CASE)
    private val balance = Regex(
        """Доступно:?$SPACE++[+\-−]?$SPACE*+$AMOUNT$SPACE*+$CURRENCY[.]?""",
        RegexOption.IGNORE_CASE,
    )
    private val conflictingText = Regex(
        """(?<!\p{L})(?:Покупка(?:$SPACE*[:,]|$SPACE+на(?!\p{L}))|Списано(?!\p{L})|""" +
            """(?:отклон[её]н[аоы]?|отмен[её]н[аоы]?|заблокирован[аоы]?|""" +
            """не$SPACE+(?:прош[её]л|прошл[аои]|выполнен[аоы]?)|недостаточно$SPACE+средств)(?!\p{L}))""",
        RegexOption.IGNORE_CASE,
    )
    private val amount = Regex(AMOUNT)

    fun parseSmsText(text: String): Result? {
        val message = text.trim()
        val purchase = purchaseHeader.matchAt(message, 0) ?: return null
        return parseSms(message, purchase)
    }

    fun parse(text: String): Result? {
        parseSmsText(text)?.let { return it }

        val payment = YandexPayParser.parse("com.yandex.bank", mapOf("android.text" to text)) ?: return null
        return when (payment.kind) {
            YandexPayParser.Kind.PURCHASE -> Result(payment.amountMinor, payment.cardLastFour, merchant = null)
            YandexPayParser.Kind.DEBIT -> Result(payment.amountMinor, payment.cardLastFour, merchant = null, debit = true)
            else -> null
        }
    }

    fun amountMinor(raw: String): Long? {
        val value = raw.trim()
        if (!amount.matches(value)) return null

        val parts = value.filterNot(Char::isWhitespace).split(',', '.')
        val kopecks = parts.getOrElse(1) { "" }.padEnd(2, '0')
        return (parts[0] + kopecks).toLongOrNull()?.takeIf { it > 0 }
    }

    private fun parseSms(message: String, purchase: MatchResult): Result? {
        val merchantStart = purchase.range.last + 1
        val available = balanceLabel.find(message, merchantStart) ?: return null
        if (!balance.matches(message.substring(available.range.first))) return null

        val merchantSection = message.substring(merchantStart, available.range.first)
        val trimmed = merchantSection.trimEnd()
        val merchant = when {
            trimmed.endsWith('.') -> trimmed.dropLast(1).trimEnd()
            merchantSection.drop(trimmed.length).any { it == '\n' || it == '\r' } -> trimmed
            else -> return null
        }
        if (merchant.length > 120 || merchant.none(Char::isLetterOrDigit) || conflictingText.containsMatchIn(merchant)) return null

        val amountMinor = amountMinor(purchase.groupValues[2]) ?: return null
        return Result(amountMinor, purchase.groupValues[1], merchant)
    }
}
