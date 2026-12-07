package dev.local.remotesync.data

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** 配对二维码（SPEC §3.6）。只含地址与名称，不含令牌。 */
data class PairCode(val host: String, val port: Int, val deviceName: String?)

sealed interface PairCodeScan {
    data class Scanned(val code: PairCode) : PairCodeScan
    data object NotPairCode : PairCodeScan
    data object NewerVersion : PairCodeScan
}

object PairCodeReader {

    fun read(text: String): PairCodeScan {
        if (text.toByteArray(Charsets.UTF_8).size > 512) return PairCodeScan.NotPairCode
        val root = runCatching { Json.parseToJsonElement(text) }.getOrNull()
        if (root !is JsonObject) return PairCodeScan.NotPairCode
        if (stringValue(root, "app") != "remotesync" || stringValue(root, "kind") != "pair") {
            return PairCodeScan.NotPairCode
        }
        // 版本先判：新版才有新字段，缺它们不算「不是配对码」
        val protocol = intValue(root, "protocol") ?: return PairCodeScan.NotPairCode
        if (protocol <= 0) return PairCodeScan.NotPairCode
        if (protocol > 1) return PairCodeScan.NewerVersion
        val host = stringValue(root, "host")?.trim() ?: return PairCodeScan.NotPairCode
        val port = intValue(root, "port") ?: return PairCodeScan.NotPairCode
        if (AddressInput.problem(host, port) != null) return PairCodeScan.NotPairCode
        val deviceName = stringValue(root, "deviceName")?.takeIf { it.isNotEmpty() }
        return PairCodeScan.Scanned(PairCode(host, port, deviceName))
    }

    /** 只有带引号的字符串算字符串，数字与 null 都不算 */
    private fun stringValue(obj: JsonObject, key: String): String? {
        val value = obj[key] as? JsonPrimitive ?: return null
        return if (value.isString) value.content else null
    }

    /** 只有不带引号的整数算整数，"1" 与 1.5 都不算 */
    private fun intValue(obj: JsonObject, key: String): Int? {
        val value = obj[key] as? JsonPrimitive ?: return null
        return if (value.isString) null else value.content.toIntOrNull()
    }
}
