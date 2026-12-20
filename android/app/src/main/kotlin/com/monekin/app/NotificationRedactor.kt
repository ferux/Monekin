package com.monekin.app

import java.text.Normalizer

internal object NotificationRedactor {
    private const val REDACTED = "[redacted]"
    private const val SAMPLE_DIGITS = "1234567890"
    private const val WHITESPACE = """\p{Z}\u0009-\u000D\u001C-\u001F\u0085"""

    private val bankingWords = setOf(
        "account", "amount", "available", "balance", "card", "cash", "charge", "commission",
        "credit", "credited", "currency", "date", "debit", "debited", "declined", "fee", "incoming",
        "merchant", "outgoing", "paid", "payment", "purchase", "received", "refund", "sent",
        "time", "total", "transaction", "transfer", "withdrawal", "from", "to", "at",
        "баланс", "возврат", "входящий", "выдача", "дата", "доступно", "доступный", "зачисление", "карта",
        "карте", "карты", "карту", "комиссия", "наличные", "операция", "оплата", "остаток",
        "перевод", "платеж", "платёж", "покупка", "пополнение", "снятие", "списание", "сумма",
        "списано", "пэй", "сейва", "кешбэк", "кэшбэк", "баллов", "плюса", "накопительного", "с",
        "счет", "счёт", "счета", "счёта", "счете", "счёте", "по", "на", "из",
        "գումար", "գործարք", "քարտ", "քարտից", "վճարում", "փոխանցում", "մնացորդ", "հաշիվ",
        "կանխիկացում", "ելքագրում", "վերադարձ",
    )
    private val currencies = setOf(
        "amd", "aed", "chf", "cny", "eur", "gbp", "gel", "jpy", "kzt", "rub", "rur", "try",
        "usd", "uzs", "руб", "др", "դրամ",
    )

    private val securityPrefixes = listOf(
        "auth", "confirm", "credential", "login", "passcode", "password", "security", "verif",
        "авторизац", "аутентификац", "безопасност", "верификац", "войд", "идентификац",
        "одноразов", "парол", "подтверж", "подтверд", "проверочн",
        "գաղտնաբառ", "գաղտնագիր", "հաստատ", "անվտանգ", "նույնականաց", "վավերաց", "մուտք",
    )
    private val securityWords = setOf(
        "access", "code", "codes", "token", "tokens", "signin", "вход", "входа", "входе", "входом",
        "код", "кода", "коды", "кодом", "никому", "пин", "токен", "կոդ", "կոդը", "կոդն", "կոդով",
    )
    private val letters = Regex("""\p{L}++""")
    private val standaloneCode = Regex("""\s*\p{N}(?:[\s-]?\p{N}){3,7}\s*""")
    private val invisibleMarks = Regex("""[\p{Cc}\p{Cf}\p{M}]++""")
    private val securityPhrases = Regex(
        """(?<!\p{L})(?:o[.\s_-]?t[.\s_-]?p|c[.\s_-]?v[.\s_-]?[vc]|p[.\s_-]?i[.\s_-]?n|""" +
            """sign[.\s_-]++in|one[\s-]++time|log[\s-]++in|never\s++share|do\s++not\s++share|""" +
            """3[\s-]*+d[\s-]*+s(?:ecure)?)(?!\p{L})""",
    )

    private val whitespace = Regex("""[$WHITESPACE]++""")
    private val chunks = Regex("""([$WHITESPACE]++)|[^$WHITESPACE]++""")
    private val domain = Regex("""\p{L}\p{N}*+[.。．｡]\p{L}{2,63}(?![\p{L}\p{N}])""")
    private val tokens = Regex(
        Regex.escape(REDACTED) +
            """|[xXхХ]{1,4}(?=\p{N})|[xXхХ]{2,4}(?![\p{L}\p{M}\p{N}])|[\p{L}\p{M}\p{N}]++|.""",
        RegexOption.DOT_MATCHES_ALL,
    )
    private val digits = Regex("""\p{N}++""")
    private val amountWithCurrency = Regex("""(\p{N}++)(\p{L}++)""")
    private val maskLetters = Regex("""[xXхХ]{1,4}""")
    private val punctuation = "!()*+,-./:;=[]_–—−•●×₽\$€£¥₾₸֏₴₹"

    fun redact(fields: Map<String, String>, packageName: String = ""): Map<String, String>? {
        if (fields.values.all { it.isEmpty() || whitespace.matches(it) } || fields.values.any(::isSensitive)) {
            return null
        }
        if (packageName == "ru.ozon.app.android" && isCarrotPromotion(fields)) return null

        return fields.mapValues { (_, text) -> mask(text) }
    }

    private fun isCarrotPromotion(fields: Map<String, String>): Boolean {
        val title = fields["android.title"] ?: fields["android.title.big"] ?: return false
        val text = fields["android.bigText"] ?: fields["android.text"] ?: return false
        return title.trim().startsWith("Начислили вам морковки", ignoreCase = true) &&
            text.contains("билеты в Фортунате", ignoreCase = true)
    }

    fun isSensitive(text: String): Boolean {
        val spaced = whitespace.replace(Normalizer.normalize(text, Normalizer.Form.NFKC), " ")
        val normalized = invisibleMarks.replace(spaced, "").lowercase()
        if (standaloneCode.matches(normalized) || securityPhrases.containsMatchIn(normalized)) return true

        return letters.findAll(normalized).any { match ->
            val word = match.value
            word in securityWords || securityPrefixes.any { word.startsWith(it) }
        }
    }

    private fun mask(text: String): String = buildString {
        for (match in chunks.findAll(text)) {
            val chunk = match.value
            when {
                match.groups[1] != null -> append(chunk)
                isPrivateChunk(chunk) -> append(REDACTED)
                else -> tokens.findAll(chunk).forEach { append(maskToken(it.value)) }
            }
        }
    }

    private fun isPrivateChunk(chunk: String): Boolean =
        '@' in chunk || "://" in chunk || chunk.startsWith("tel:", ignoreCase = true) ||
            domain.containsMatchIn(chunk)

    private fun maskToken(token: String): String = when {
        token == REDACTED -> token
        digits.matches(token) -> buildString {
            // Choose digits by position so neither the original value nor its repetitions matter.
            repeat(token.codePointCount(0, token.length)) { append(SAMPLE_DIGITS[it % SAMPLE_DIGITS.length]) }
        }
        token.lowercase() in bankingWords || token.lowercase() in currencies -> token
        token.length == 1 && token[0] in punctuation -> token
        token.length >= 2 && maskLetters.matches(token) -> token
        else -> {
            val amount = amountWithCurrency.matchEntire(token)
            if (amount != null && amount.groupValues[2].lowercase() in currencies) {
                maskToken(amount.groupValues[1]) + amount.groupValues[2]
            } else REDACTED
        }
    }
}
