import Foundation
import Testing
@testable import RemoteSyncCore

/// 和 Android 端的 LinksTest 是同一组用例，两端各跑一遍
@Suite struct LinksTests {
    @Test func findsWebAddresses() {
        let table: [(String, [String])] = [
            ("看这个 https://example.com/a?b=1#c 不错", ["https://example.com/a?b=1#c"]),
            ("HTTP://EXAMPLE.COM/A", ["HTTP://EXAMPLE.COM/A"]),
            ("www.EXAMPLE.com/Path", ["www.EXAMPLE.com/Path"]),
            ("visit WWW.example.com now", ["WWW.example.com"]),
            ("看www.example.com", ["www.example.com"]),
            ("https://example.com/a\n第二行 www.example.org/b", ["https://example.com/a", "www.example.org/b"]),
            ("https://example.com/a（备注）", ["https://example.com/a"]),
            ("https://example.com/a。", ["https://example.com/a"]),
            ("https://example.com/a！", ["https://example.com/a"]),
            ("它说：https://example.com。", ["https://example.com"]),
            ("https://example.com/\"quoted\"", ["https://example.com/"]),
            ("https://example.com/<tag>", ["https://example.com/"]),
            ("https://en.wikipedia.org/wiki/Foo_(bar)", ["https://en.wikipedia.org/wiki/Foo_(bar)"]),
            ("(https://example.com/a_(b))", ["https://example.com/a_(b)"]),
            ("https://example.com/path.", ["https://example.com/path"]),
            ("see www.example.com, then", ["www.example.com"]),
            ("https://example.com/a)).", ["https://example.com/a"]),
            ("https://example.com/a'b", ["https://example.com/a'b"]),
            ("https://example.com/a,b", ["https://example.com/a,b"]),
            ("中文https://example.com中文", ["https://example.com"]),
            ("https://example.com拿去/以后", ["https://example.com"]),
            ("https://例子.测试/路径", ["https://例子.测试/路径"]),
            ("www.例子.测试/路径", ["www.例子.测试/路径"]),
            ("https://zh.wikipedia.org/wiki/中文页面", ["https://zh.wikipedia.org/wiki/中文页面"]),
            ("https://[2606:4700:4700::1111]/a", ["https://[2606:4700:4700::1111]/a"]),
            ("https://example.com:8080/p?q=~_-.%20", ["https://example.com:8080/p?q=~_-.%20"]),
            ("https://example.com/x😀尾巴", ["https://example.com/x"]),
            ("回放在这：https://example.com/replay/42?t=90，看完告诉我。", ["https://example.com/replay/42?t=90"]),
            ("好，场地在 www.example-court.com/pitch-7，别迟到。", ["www.example-court.com/pitch-7"]),
            ("https://a.com和https://b.com", ["https://a.com", "https://b.com"]),
            ("www.a.com和www.b.org", ["www.a.com", "www.b.org"]),
            ("xhttps://a.com和https://b.com", ["https://b.com"]),
            ("https://example.com/a 和 https://example.com/a", ["https://example.com/a", "https://example.com/a"]),
            ("https://example.com/mi\u{200C}xo", ["https://example.com/mi"]),
            ("https://example.com/क\u{200D}ष尾", ["https://example.com/क"]),
            ("https://a.com/x\u{200C}和https://b.com", ["https://a.com/x", "https://b.com"]),
            ("https://a\u{0301}b.com和https://b.org", ["https://a", "https://b.org"]),
            ("https://a\u{0301}\u{200C}b和https://b.org", ["https://a", "https://b.org"]),
            ("https://example.co\u{0301}m/x和https://b.org", ["https://example.co", "https://b.org"]),
            ("用 `https://example.com` 访问", ["https://example.com"]),
            ("看下 `https://example.com/foo` 这个链接", ["https://example.com/foo"]),
            ("看下 `www.example.com/x` 这个链接", ["www.example.com/x"]),
            ("\u{212A}https://a.com/x", ["https://a.com/x"]),
            ("https://example.com/(\u{0301})", ["https://example.com/(\u{0301})"]),
            ("https://example.com/x\u{0301}尾巴", ["https://example.com/x\u{0301}尾巴"]),
        ]
        for (text, expected) in table {
            #expect(text.links == expected, "在「\(text)」里")
        }
    }

    /** 以 www. 开头的补上 https://，其余照原样打开 */
    @Test func opensWhatWasFound() {
        #expect(Links.find(in: "www.EXAMPLE.com/Path").map(\.url.absoluteString) == ["https://www.EXAMPLE.com/Path"])
        #expect(Links.find(in: "visit WWW.example.com now").map(\.url.absoluteString) == ["https://WWW.example.com"])
        #expect(Links.find(in: "https://example.com/a?b=1#c").map(\.url.absoluteString) == ["https://example.com/a?b=1#c"])
        #expect(Links.find(in: "HTTP://EXAMPLE.COM/A").map(\.url.absoluteString) == ["http://EXAMPLE.COM/A"])
        #expect(Links.find(in: "看下 `https://example.com/foo` 这个链接").map(\.url.absoluteString) == ["https://example.com/foo"])
    }

    @Test func leavesEverythingElseAlone() {
        let texts = [
            "", "example.com", "foo@example.com", "mailto:foo@example.com",
            "ftp://example.com/file", "file:///tmp/a.txt", "ssh://user@host/repo.git", "javascript:alert(1)",
            "http://", "www.", "https://?x", "https:///path", "www./path",
            "somewww.example.com", "awww.png", "web.www.example.com", "x_www.example.com", "ahttps://example.com",
            "192.168.1.5", "hello.world", "v1.2.3",
        ]
        for text in texts {
            #expect(Links.find(in: text).isEmpty, "「\(text)」里不该认出网址")
        }
    }
}

private extension String {
    var links: [String] {
        Links.find(in: self).map { String(self[$0.range]) }
    }
}
