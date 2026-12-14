package dev.local.remotesync

import dev.local.remotesync.data.AddressInput
import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.FileName
import dev.local.remotesync.data.FileMeta
import dev.local.remotesync.data.Ids
import dev.local.remotesync.data.InfoResponse
import dev.local.remotesync.data.Links
import dev.local.remotesync.data.LocalConfig
import dev.local.remotesync.data.NameLookup
import dev.local.remotesync.data.NetPolicy
import dev.local.remotesync.data.PairRequest
import dev.local.remotesync.data.PairResponse
import dev.local.remotesync.data.Peer
import dev.local.remotesync.data.ProtocolError
import dev.local.remotesync.data.Receipt
import dev.local.remotesync.data.SendFailure
import dev.local.remotesync.data.TextPayload
import dev.local.remotesync.data.Tokens
import dev.local.remotesync.data.Wire
import dev.local.remotesync.data.newId
import dev.local.remotesync.data.network
import dev.local.remotesync.net.PeerClient
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.UnknownHostException
import java.util.Base64

/** 与 Mac 端 ProtocolTests.swift 是同一组用例，两端各跑一遍 */
class WireProtocolTest {
    @Test
    fun textPayloadUsesProtocolFieldNames() {
        val payload = TextPayload("0F3A9C2E-5B41-4F8D-9A27-6C1D2E3F4A5B", "text", "你好", 1_000)
        val json = String(Wire.encode(payload), Charsets.UTF_8)
        assertEquals("""{"id":"0F3A9C2E-5B41-4F8D-9A27-6C1D2E3F4A5B","kind":"text","text":"你好","createdAt":1000}""", json)
    }

    @Test
    fun infoSerializesProtocolAsLowercaseKey() {
        val json = String(Wire.encode(InfoResponse(deviceName = "Mac", port = 57_290)), Charsets.UTF_8)
        assertTrue(json.contains("\"protocol\":1"))
        assertTrue(json.contains("\"app\":\"remotesync\""))
    }

    @Test
    fun payloadsRoundTrip() {
        val meta = FileMeta(newId(), "file", "截图 2026.png", "image/png", 1_234, 7)
        assertEquals(meta, Wire.decode<FileMeta>(Wire.encode(meta)))

        val receipt = Receipt(meta.id, 99)
        assertEquals(receipt, Wire.decode<Receipt>(Wire.encode(receipt)))

        val request = PairRequest("Pad", 1, "abc")
        assertEquals(request, Wire.decode<PairRequest>(Wire.encode(request)))
    }

    @Test
    fun uuidDecodesFromLowercaseString() {
        val lower = "0f3a9c2e-5b41-4f8d-9a27-6c1d2e3f4a5b"
        val receipt = Wire.decode<Receipt>("""{"id":"$lower","receivedAt":5}""".toByteArray())
        assertEquals(lower, Ids.canonical(receipt.id))
    }

    @Test
    fun unknownKeysAreIgnored() {
        val data = """{"deviceName":"Pad","port":1,"token":"abc","future":true}""".toByteArray()
        assertEquals("Pad", Wire.decode<PairResponse>(data).deviceName)
    }

    @Test
    fun fileMetaHeaderSurvivesNonASCIIName() {
        val meta = FileMeta(newId(), "file", "年度总结 终版 v2.pdf", "application/pdf", 9, 1)
        val header = meta.headerValue
        assertTrue(header.all { it.code < 0x80 })
        assertEquals(meta, FileMeta.fromHeader(header))
    }

    @Test
    fun fileMetaRejectsBrokenHeaders() {
        fun base64(text: String) = Base64.getEncoder().encodeToString(text.toByteArray(Charsets.UTF_8))
        val kindIsText = base64(
            """{"id":"0F3A9C2E-5B41-4F8D-9A27-6C1D2E3F4A5B","kind":"text","fileName":"","mimeType":"","fileSize":1,"createdAt":1}"""
        )
        for (header in listOf("", "not base64!", base64("{}"), kindIsText)) {
            assertThrows(ProtocolError.BadRequest::class.java) { FileMeta.fromHeader(header) }
        }
    }
}

class NetPolicyTest {
    @Test
    fun allowsTailscaleAndLoopback() {
        val allowed = listOf(
            "100.109.120.118", "100.64.0.1", "100.127.255.255", "fd7a:115c:a1e0::be2d:7877",
            "127.0.0.1", "::1", "::ffff:100.109.120.118", "::ffff:646d:7876", "[fd7a:115c:a1e0::1]",
            "fd7a:115c:a1e0::1%en0", " 100.64.0.1 ", "0:0:0:0:0:ffff:100.109.120.118",
        )
        for (host in allowed) assertTrue(host, ConnectionMode.Tailscale.network.admits(host))
    }

    @Test
    fun rejectsEverythingElse() {
        val rejected = listOf(
            "", "192.168.1.5", "10.0.0.2", "100.63.255.255", "100.128.0.1", "::ffff:192.168.1.5",
            "fd7a:115c:a1e1::1", "fd00::1", "fe80::1", "example.ts.net", "localhost", "0.0.0.0",
            "[fd7a:115c:a1e0::1]:57290", "100.64.0.1:57290",
        )
        for (host in rejected) assertFalse(host, ConnectionMode.Tailscale.network.admits(host))
    }

    /** 飞连放行私网和回环。边界点对着 10/8、172.16/12、192.168/16 三段（SPEC §3.1） */
    @Test
    fun feilianModeAllowsPrivateNetworksAndLoopback() {
        val allowed = listOf(
            "10.0.0.1", "10.255.255.254", "172.16.0.1", "172.31.255.255", "192.168.0.1", "192.168.255.255",
            "::ffff:192.168.1.5", "172.28.96.60", "192.168.58.204", "192.168.58.151", "127.0.0.1", "::1",
        )
        for (host in allowed) assertTrue(host, ConnectionMode.Feilian.network.admits(host))
    }

    /** 飞连不放行 Tailscale 网段，两档互斥；169.254 和公网也进不来 */
    @Test
    fun feilianModeRejectsEverythingOutsidePrivateNetworks() {
        val rejected = listOf(
            "9.255.255.255", "11.0.0.0", "172.15.255.255", "172.32.0.0", "192.167.1.1", "192.169.1.1",
            "::ffff:100.64.0.1", "100.64.0.1", "100.127.255.255", "fd7a:115c:a1e0::1", "169.254.1.1",
            "8.8.8.8", "example.com", "",
        )
        for (host in rejected) assertFalse(host, ConnectionMode.Feilian.network.admits(host))
    }

    @Test
    fun canonicalAddress() {
        val table = listOf(
            Triple("::ffff:127.0.0.1", "127.0.0.1", "mapped loopback"),
            Triple("::ffff:646d:7876", "100.109.120.118", "mapped tailscale"),
            Triple("127.0.0.1", "127.0.0.1", "plain"),
            Triple("[FD7A:115C:A1E0:0000:0000:0000:0000:0001]", "fd7a:115c:a1e0::1", "compressed lowercase"),
            Triple(" Pad.Tail.ts.net ", "pad.tail.ts.net", "domain"),
            Triple("fd7a:115c:a1e0:0:0:0:0:1", "fd7a:115c:a1e0::1", "full form"),
            Triple("::ffff:7f00:1", "127.0.0.1", "hex mapped"),
            Triple("::1", "::1", "leading zeros"),
            Triple("0:0:0:0:0:0:0:1", "::1", "full form loopback"),
            Triple("0:0:0:0:0:0:0:0", "::", "all zeros"),
            Triple("fd7a:115c:a1e0:be2d:7877:0:0:0", "fd7a:115c:a1e0:be2d:7877::", "trailing zeros"),
            Triple("1:0:0:2:0:0:3:4", "1::2:0:0:3:4", "tied runs take the first"),
            Triple("0:0:0:0:0:ffff:127.0.0.1", "127.0.0.1", "dotted mapped without a gap"),
            Triple("1:2:3:4:5:6:1.2.3.4", "1:2:3:4:5:6:102:304", "dotted tail without a gap"),
            Triple("127.0.0.0001", "127.0.0.1", "leading zeros in IPv4"),
            Triple("1:0:2:3:4:5:6:7", "1:0:2:3:4:5:6:7", "single zero group is not compressed"),
        )
        for ((input, expected, name) in table) assertEquals(name, expected, NetPolicy.canonicalAddress(input))
    }

    @Test
    fun sameAddressIgnoresNotation() {
        assertTrue(NetPolicy.sameAddress("::ffff:7f00:1", "127.0.0.1"))
        assertTrue(NetPolicy.sameAddress("fd7a:115c:a1e0:0:0:0:0:1", "[fd7a:115c:a1e0::1]"))
        assertFalse(NetPolicy.sameAddress("127.0.0.1", "127.0.0.2"))
        assertTrue(NetPolicy.sameAddress("Pad.ts.net", "pad.ts.net"))
    }
}

class TokensTest {
    @Test
    fun generatedTokenIsBase64URLWithoutPadding() {
        val token = Tokens.generate()
        assertEquals(43, token.length)
        assertTrue(Tokens.looksValid(token))
        assertTrue(token.all { it.code < 0x80 && it != '+' && it != '/' && it != '=' })
    }

    @Test
    fun tokensAreUnique() {
        val tokens = (0 until 200).map { Tokens.generate() }.toSet()
        assertEquals(200, tokens.size)
    }

    @Test
    fun normalizeStripsPastedWhitespace() {
        assertEquals("abc", Tokens.normalize("  abc\r\n"))
    }

    @Test
    fun looksValidRejectsMalformed() {
        for (token in listOf("", "short", "has space in it", "含中文的令牌含中文的令牌含中文", "a".repeat(201))) {
            assertFalse(token, Tokens.looksValid(token))
        }
    }

    @Test
    fun constantTimeEquals() {
        val table = listOf(
            Triple("abc", "abc", true), Triple("abc", "abd", false), Triple("abc", "ab", false),
            Triple("", "", true), Triple("", "a", false),
        )
        for ((a, b, expected) in table) assertEquals("$a / $b", expected, Tokens.constantTimeEquals(a, b))
    }
}

class FileNameTest {
    @Test
    fun sanitizesForDisk() {
        val table = listOf(
            "report.pdf" to "report.pdf",
            "../../etc/passwd" to "passwd",
            "C:\\Windows\\win.ini" to "C__Windows_win.ini",
            "a/b/c.txt" to "c.txt",
            ".." to "file",
            "." to "file",
            "" to "file",
            "bad\nname" to "bad_name",
        )
        for ((input, expected) in table) assertEquals(input, expected, FileName.sanitized(input))
    }

    @Test
    fun longNamesAreCutByBytesKeepingTheExtension() {
        // Linux 文件名上限是 255 字节，一个汉字占三个
        val disk = FileName.forDisk(FileName.sanitized("文".repeat(150) + ".pdf"))
        assertTrue(disk.endsWith(".pdf"))
        assertTrue(disk.toByteArray(Charsets.UTF_8).size <= 240)
        assertTrue(disk.startsWith("文文文"))
        val emoji = FileName.forDisk(FileName.sanitized("😀".repeat(150) + ".pdf"))
        assertTrue(emoji.endsWith(".pdf"))
        assertTrue(emoji.toByteArray(Charsets.UTF_8).size <= 240)
    }
}

class AddressInputTest {
    @Test
    fun validates() {
        val table = listOf(
            Triple("xiaomi-pad-9-pro-max.tail31b91.ts.net", 57_290, null),
            Triple("100.109.120.118", 57_290, null),
            Triple("fd7a:115c:a1e0::1", 1, null),
            Triple("[fd7a::1]", 65_535, null),
            Triple("my mac", 57_290, "地址里只能有字母、数字、点、冒号和短横线"),
            Triple("pad|tail", 57_290, "地址里只能有字母、数字、点、冒号和短横线"),
            Triple("", 57_290, "请输入对方设备的地址"),
            Triple("pad.ts.net", 0, "端口需在 1 到 65535 之间"),
            Triple("pad.ts.net", 70_000, "端口需在 1 到 65535 之间"),
        )
        for ((host, port, expected) in table) assertEquals(host, expected, AddressInput.problem(host, port))
    }

    @Test
    fun invalidAddressIsAnErrorNotACrash() {
        val broken = Peer(newId(), "x", "my mac", -5, "t")
        assertThrows(SendFailure.Transport::class.java) { runBlocking { PeerClient(broken, ownToken = "x").fetchInfo() } }
        assertThrows(SendFailure.Transport::class.java) {
            runBlocking { PeerClient.pair("my mac", 57_290, LocalConfig("甲", 1, "t")) }
        }
    }
}

/** 与 Mac 端 LinksTests.swift 是同一组用例，两端各跑一遍 */
class LinksTest {
    @Test
    fun findsWebAddresses() {
        val table = listOf(
            "看这个 https://example.com/a?b=1#c 不错" to listOf("https://example.com/a?b=1#c"),
            "HTTP://EXAMPLE.COM/A" to listOf("HTTP://EXAMPLE.COM/A"),
            "www.EXAMPLE.com/Path" to listOf("www.EXAMPLE.com/Path"),
            "visit WWW.example.com now" to listOf("WWW.example.com"),
            "看www.example.com" to listOf("www.example.com"),
            "https://example.com/a\n第二行 www.example.org/b" to listOf("https://example.com/a", "www.example.org/b"),
            "https://example.com/a（备注）" to listOf("https://example.com/a"),
            "https://example.com/a。" to listOf("https://example.com/a"),
            "https://example.com/a！" to listOf("https://example.com/a"),
            "它说：https://example.com。" to listOf("https://example.com"),
            "https://example.com/\"quoted\"" to listOf("https://example.com/"),
            "https://example.com/<tag>" to listOf("https://example.com/"),
            "https://en.wikipedia.org/wiki/Foo_(bar)" to listOf("https://en.wikipedia.org/wiki/Foo_(bar)"),
            "(https://example.com/a_(b))" to listOf("https://example.com/a_(b)"),
            "https://example.com/path." to listOf("https://example.com/path"),
            "see www.example.com, then" to listOf("www.example.com"),
            "https://example.com/a))." to listOf("https://example.com/a"),
            "https://example.com/a'b" to listOf("https://example.com/a'b"),
            "https://example.com/a,b" to listOf("https://example.com/a,b"),
            "中文https://example.com中文" to listOf("https://example.com"),
            "https://example.com拿去/以后" to listOf("https://example.com"),
            "https://例子.测试/路径" to listOf("https://例子.测试/路径"),
            "www.例子.测试/路径" to listOf("www.例子.测试/路径"),
            "https://zh.wikipedia.org/wiki/中文页面" to listOf("https://zh.wikipedia.org/wiki/中文页面"),
            "https://[2606:4700:4700::1111]/a" to listOf("https://[2606:4700:4700::1111]/a"),
            "https://example.com:8080/p?q=~_-.%20" to listOf("https://example.com:8080/p?q=~_-.%20"),
            "https://example.com/x😀尾巴" to listOf("https://example.com/x"),
            "回放在这：https://example.com/replay/42?t=90，看完告诉我。" to listOf("https://example.com/replay/42?t=90"),
            "好，场地在 www.example-court.com/pitch-7，别迟到。" to listOf("www.example-court.com/pitch-7"),
            "https://a.com和https://b.com" to listOf("https://a.com", "https://b.com"),
            "www.a.com和www.b.org" to listOf("www.a.com", "www.b.org"),
            "xhttps://a.com和https://b.com" to listOf("https://b.com"),
            "https://example.com/a 和 https://example.com/a" to listOf("https://example.com/a", "https://example.com/a"),
            "https://example.com/mi\u200Cxo" to listOf("https://example.com/mi"),
            "https://example.com/क\u200Dष尾" to listOf("https://example.com/क"),
            "https://a.com/x\u200C和https://b.com" to listOf("https://a.com/x", "https://b.com"),
            "https://a\u0301b.com和https://b.org" to listOf("https://a", "https://b.org"),
            "https://a\u0301\u200Cb和https://b.org" to listOf("https://a", "https://b.org"),
            "https://example.co\u0301m/x和https://b.org" to listOf("https://example.co", "https://b.org"),
            "用 `https://example.com` 访问" to listOf("https://example.com"),
            "看下 `https://example.com/foo` 这个链接" to listOf("https://example.com/foo"),
            "看下 `www.example.com/x` 这个链接" to listOf("www.example.com/x"),
            "\u212Ahttps://a.com/x" to listOf("https://a.com/x"),
            "https://example.com/(\u0301)" to listOf("https://example.com/(\u0301)"),
            "https://example.com/x\u0301尾巴" to listOf("https://example.com/x\u0301尾巴"),
        )
        for ((text, expected) in table) assertEquals(text, expected, text.links())
    }

    /** 以 www. 开头的补上 https://，其余照原样打开 */
    @Test
    fun opensWhatWasFound() {
        assertEquals(listOf("https://www.EXAMPLE.com/Path"), Links.find("www.EXAMPLE.com/Path").map { it.url })
        assertEquals(listOf("https://WWW.example.com"), Links.find("visit WWW.example.com now").map { it.url })
        assertEquals(listOf("https://example.com/a?b=1#c"), Links.find("https://example.com/a?b=1#c").map { it.url })
        assertEquals(listOf("http://EXAMPLE.COM/A"), Links.find("HTTP://EXAMPLE.COM/A").map { it.url })
        assertEquals(listOf("https://example.com/foo"), Links.find("看下 `https://example.com/foo` 这个链接").map { it.url })
    }

    @Test
    fun leavesEverythingElseAlone() {
        val texts = listOf(
            "", "example.com", "foo@example.com", "mailto:foo@example.com",
            "ftp://example.com/file", "file:///tmp/a.txt", "ssh://user@host/repo.git", "javascript:alert(1)",
            "http://", "www.", "https://?x", "https:///path", "www./path",
            "somewww.example.com", "awww.png", "web.www.example.com", "x_www.example.com", "ahttps://example.com",
            "192.168.1.5", "hello.world", "v1.2.3",
        )
        for (text in texts) assertTrue(text, Links.find(text).isEmpty())
    }
}

/** 与 Mac 端 NameLookupTests.swift 是同一组用例 */
class NameLookupTest {
    @Test
    fun resolvesEveryAddressOfTheName() {
        assertTrue(NameLookup.addresses("localhost").toSet().containsAll(setOf("127.0.0.1", "::1")))
    }

    @Test
    fun literalsSkipTheResolver() {
        assertEquals(listOf("100.64.1.8"), NameLookup.addresses("100.64.1.8"))
        assertEquals(listOf("fd7a:115c:a1e0::1"), NameLookup.addresses("[FD7A:115C:A1E0::1]"))
        assertEquals(listOf("127.0.0.1"), NameLookup.addresses("::ffff:127.0.0.1"))
    }

    @Test
    fun unknownNameThrows() {
        assertThrows(UnknownHostException::class.java) { NameLookup.addresses("no-such-host.invalid.") }
    }

    @Test
    fun blankNamesThrow() {
        assertThrows(UnknownHostException::class.java) { NameLookup.addresses("") }
        assertThrows(UnknownHostException::class.java) { NameLookup.addresses("  ") }
    }
}

private fun String.links(): List<String> = Links.find(this).map { substring(it.start, it.end) }
