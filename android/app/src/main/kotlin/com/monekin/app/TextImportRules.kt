package com.monekin.app

import com.google.re2j.Matcher
import com.google.re2j.Pattern
import com.google.re2j.PatternSyntaxException
import java.util.Currency
import java.util.Locale

internal class TextImportRules(expressions: List<String>) {
    private val patterns: List<Pattern>

    init {
        require(expressions.size <= MAX_PATTERNS)
        patterns = expressions.map(::compile)
    }

    fun parse(text: String): PurchaseMessageParser.Result? =
        parse(text, PurchaseMessageParser::parse)

    fun parseNotification(text: String): PurchaseMessageParser.Result? =
        parse(text, PurchaseMessageParser::parseSmsText)

    fun testRule(text: String): PurchaseMessageParser.Result? {
        require(patterns.size == 1)
        return parse(text) { null }
    }

    private fun parse(
        text: String,
        fallback: (String) -> PurchaseMessageParser.Result?,
    ): PurchaseMessageParser.Result? {
        if (text.length > MAX_TEXT_LENGTH) return null

        val message = text.trim()
        if (message.isEmpty() || message.contains("[redacted]", ignoreCase = true)) return null
        if ((message.startsWith('{') || message.startsWith('[')) &&
            message.contains("\"package\"") && message.contains("\"fields\"")
        ) return null
        if (NotificationRedactor.isSensitive(message) || failedPayment.containsMatchIn(message)) return null

        for (pattern in patterns) {
            val matcher = pattern.matcher(message)
            if (matcher.find()) return parseMatch(pattern, matcher)
        }

        return fallback(message)
    }

    private fun parseMatch(pattern: Pattern, matcher: Matcher): PurchaseMessageParser.Result? {
        val amountMinor = matcher.group("amount")?.let(PurchaseMessageParser::amountMinor) ?: return null
        val currency = matcher.group("currency")?.let(::currencyCode) ?: return null
        val groups = pattern.namedGroups()

        val card = groups["card"]?.let(matcher::group)?.trim()?.takeIf(String::isNotEmpty)
        val cardLastFour = card?.let { cardSuffix.matchEntire(it)?.groupValues?.get(1) ?: return null }
        val merchant = groups["merchant"]?.let(matcher::group)
        if (merchant?.any { it.isISOControl() || Character.getType(it) == Character.FORMAT.toInt() } == true) {
            return null
        }
        val merchantName = merchant?.trim()?.take(MAX_MERCHANT_LENGTH)?.trimEnd()
            ?.trimEnd(Char::isHighSurrogate)?.takeIf(String::isNotEmpty)

        if (matcher.find()) return null
        return PurchaseMessageParser.Result(amountMinor, cardLastFour, merchantName, currency)
    }

    private companion object {
        const val MAX_PATTERNS = 20
        const val MAX_PATTERN_LENGTH = 512
        const val MAX_TEXT_LENGTH = 2_048
        const val MAX_MERCHANT_LENGTH = 120

        val requiredGroups = setOf("amount", "currency")
        val allowedGroups = requiredGroups + setOf("card", "merchant")
        val cardSuffix = Regex("""[*•●xXхХ]{0,4}([0-9]{4})""")
        val isoCode = Regex("[A-Z]{3}")
        val failedPayment = Regex(
            """(?<!\p{L})(?:declined|denied|failed|cancell?ed|rejected|unsuccessful|blocked|""" +
                """not[\s\p{Zs}]+(?:processed|completed|approved)|insufficient[\s\p{Zs}]+funds|""" +
                """отклон[её]н[аоы]?|отмен[её]н[аоы]?|заблокирован[аоы]?|""" +
                """не[\s\p{Zs}]+(?:прош[её]л|прошл[аои]|выполнен[аоы]?|соверш[её]н[аоы]?)|""" +
                """недостаточно[\s\p{Zs}]+средств)(?!\p{L})""",
            RegexOption.IGNORE_CASE,
        )

        fun compile(expression: String): Pattern {
            require(expression.isNotBlank() && expression.length <= MAX_PATTERN_LENGTH)

            val pattern = try {
                Pattern.compile(expression, Pattern.CASE_INSENSITIVE)
            } catch (_: PatternSyntaxException) {
                throw IllegalArgumentException("Invalid filter expression")
            }
            val names = pattern.namedGroups().keys
            require(names.containsAll(requiredGroups) && allowedGroups.containsAll(names))

            return pattern
        }

        fun currencyCode(raw: String): String? {
            val code = when (val currency = raw.trim().uppercase(Locale.ROOT)) {
                "₽", "RUR" -> "RUB"
                "$" -> "USD"
                "€" -> "EUR"
                "֏" -> "AMD"
                else -> currency
            }
            if (!isoCode.matches(code)) return null

            return try {
                Currency.getInstance(code).currencyCode
            } catch (_: IllegalArgumentException) {
                null
            }
        }
    }
}
