package com.monekin.app

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

internal fun PurchaseMessageParser.Result.toChannel(): Map<String, Any?> = mapOf(
    "amountMinor" to amountMinor,
    "currency" to currency,
    "cardLastFour" to cardLastFour,
    "merchant" to merchant,
    "debit" to debit,
)

internal data class TextFilter(val name: String, val expression: String, val enabled: Boolean) {
    init {
        require(name.isNotBlank() && name.length <= 64)
    }

    fun toMap() = mapOf("name" to name, "expression" to expression, "enabled" to enabled)
}

internal class TextImportOptions(val filters: List<TextFilter> = emptyList()) {
    // Validate disabled rules too. Reuse the compiled active rules between captures.
    init {
        require(filters.size <= 20)
        for (filter in filters) {
            if (!filter.enabled) TextImportRules(listOf(filter.expression))
        }
    }

    val rules = TextImportRules(filters.filter { it.enabled }.map { it.expression })

    companion object {
        fun read(data: JSONArray?): TextImportOptions {
            if (data == null) return TextImportOptions()

            return try {
                TextImportOptions(List(data.length()) { index ->
                    val item = data.getJSONObject(index)
                    TextFilter(item.getString("name"), item.getString("expression"), item.getBoolean("enabled"))
                })
            } catch (_: JSONException) {
                TextImportOptions()
            } catch (_: IllegalArgumentException) {
                TextImportOptions()
            }
        }
    }
}
