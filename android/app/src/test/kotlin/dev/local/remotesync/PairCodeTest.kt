package dev.local.remotesync

import dev.local.remotesync.data.PairCodeReader
import dev.local.remotesync.data.PairCodeScan
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** 与 Mac 端同一组用例（SPEC §3.6 扫描方判定） */
class PairCodeTest {

    /** 字段值是原样的 JSON 片段；传空串表示整个字段缺失 */
    private fun pairJson(
        app: String = "\"remotesync\"",
        kind: String = "\"pair\"",
        protocol: String = "1",
        host: String = "\"100.119.43.15\"",
        port: String = "57290",
        deviceName: String = "\"高子蒙的MacBook Pro\"",
        extra: String = "",
    ): String {
        val fields = buildList {
            add("\"app\":$app")
            add("\"kind\":$kind")
            if (protocol.isNotEmpty()) add("\"protocol\":$protocol")
            if (host.isNotEmpty()) add("\"host\":$host")
            if (port.isNotEmpty()) add("\"port\":$port")
            if (deviceName.isNotEmpty()) add("\"deviceName\":$deviceName")
            if (extra.isNotEmpty()) add(extra)
        }
        return "{" + fields.joinToString(",") + "}"
    }

    private fun read(text: String): PairCodeScan = PairCodeReader.read(text)

    private fun readScanned(text: String): PairCodeScan.Scanned {
        val scan = read(text)
        assertTrue("应为 Scanned，实际 $scan", scan is PairCodeScan.Scanned)
        return scan as PairCodeScan.Scanned
    }

    @Test
    fun validCodeParsesAddressAndName() {
        val scanned = readScanned(
            """{"app":"remotesync","kind":"pair","protocol":1,"host":"100.119.43.15","port":57290,"deviceName":"高子蒙的MacBook Pro"}""",
        )
        assertEquals("100.119.43.15", scanned.code.host)
        assertEquals(57290, scanned.code.port)
        assertEquals("高子蒙的MacBook Pro", scanned.code.deviceName)
    }

    /** 和 Mac 出码测的是同一个字面量。不能用的地址跳过，写坏了就只用 host，旧码没有这个键 */
    @Test
    fun severalAddressesComeFromHosts() {
        val golden = """{"app":"remotesync","kind":"pair","protocol":1,"host":"100.119.43.15","port":57290,"hosts":["100.119.43.15","192.168.1.5"],"deviceName":"Mac"}"""
        assertEquals(listOf("100.119.43.15", "192.168.1.5"), readScanned(golden).code.hosts)
        assertEquals(listOf("192.168.1.5"), readScanned(pairJson(extra = """"hosts":["8.8.8.8",5,"192.168.1.5"]""")).code.hosts)
        for (extra in listOf("", """"hosts":"192.168.1.5"""", """"hosts":[]""")) {
            assertEquals(emptyList<String>(), readScanned(pairJson(extra = extra)).code.hosts)
        }
    }

    @Test
    fun deviceNameKeepsEscapedCharacters() {
        val scanned = readScanned(pairJson(deviceName = "\"说\\\"你好\\\"\\\\路径\""))
        assertEquals("说\"你好\"\\路径", scanned.code.deviceName)
    }

    @Test
    fun unknownFieldIsIgnored() {
        assertTrue(read(pairJson(extra = "\"extra\":{\"x\":1}")) is PairCodeScan.Scanned)
    }

    @Test
    fun deviceNameMissingBlankOrNumberGivesNull() {
        fun deviceName(json: String): String? = readScanned(json).code.deviceName
        assertEquals(null, deviceName(pairJson(deviceName = "")))
        assertEquals(null, deviceName(pairJson(deviceName = "\"\"")))
        assertEquals(null, deviceName(pairJson(deviceName = "123")))
    }

    @Test
    fun notPairCodeCases() {
        listOf(
            "",
            "hello",
            "[]",
            "\"str\"",
            "123",
            pairJson(app = "\"other\""),
            pairJson(kind = "\"info\""),
            pairJson(protocol = "0"),
            pairJson(protocol = "-1"),
            pairJson(protocol = "\"1\""),
            pairJson(protocol = "1.5"),
            pairJson(protocol = ""),
            pairJson(host = ""),
            pairJson(host = "\"\""),
            pairJson(host = "\"a b\""),
            pairJson(host = "\"<script>\""),
            pairJson(port = ""),
            pairJson(port = "0"),
            pairJson(port = "65536"),
            pairJson(port = "\"57290\""),
            "a".repeat(513),
        ).forEach { json ->
            assertEquals("应为 NotPairCode：$json", PairCodeScan.NotPairCode, read(json))
        }
    }

    @Test
    fun newerProtocolReportsNewerVersion() {
        assertEquals(PairCodeScan.NewerVersion, read("""{"app":"remotesync","kind":"pair","protocol":2}"""))
    }
}
