package io.github.lnikitin.asterleo.core

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.longOrNull

/** A row keeps every field it came with, so that fields added by a newer server survive an edit on this device. */
typealias Row = Map<String, JsonElement>

private val JsonElement?.plain get() = (this as? JsonPrimitive)?.takeIf { it !is JsonNull && !it.isString }

val JsonElement?.string: String? get() = (this as? JsonPrimitive)?.takeIf { it.isString }?.content
val JsonElement?.bool: Boolean? get() = plain?.booleanOrNull
val JsonElement?.double: Double? get() = plain?.doubleOrNull
val JsonElement?.long: Long? get() = plain?.run { longOrNull ?: doubleOrNull?.toLong() }
val JsonElement?.array: List<JsonElement>? get() = this as? JsonArray
val JsonElement?.obj: Row? get() = this as? JsonObject

/** Fields of a row or of a request. */
fun row(vararg fields: Pair<String, Any?>): Row = fields.associate { (k, v) -> k to json(v) }

fun json(v: Any?): JsonElement = when (v) {
    null -> JsonNull
    is JsonElement -> v
    is String -> JsonPrimitive(v)
    is Boolean -> JsonPrimitive(v)
    is Number -> JsonPrimitive(v)
    is Map<*, *> -> JsonObject(v.entries.associate { (k, x) -> k as String to json(x) })
    is Iterable<*> -> JsonArray(v.map(::json))
    else -> error("no JSON for ${v::class}")
}

/** Null if [text] is not a JSON object. */
fun parseObject(text: String): Row? = runCatching { Json.parseToJsonElement(text) }.getOrNull().obj
