import Testing
@testable import RemoteSyncCore

@Suite struct NameLookupTests {
    @Test func resolvesEveryAddressOfTheName() async throws {
        let addresses = Set(try await NameLookup.addresses(of: "localhost"))
        #expect(addresses.isSuperset(of: ["127.0.0.1", "::1"]))
    }

    @Test func literalsSkipTheResolver() async throws {
        #expect(try await NameLookup.addresses(of: "100.64.1.8") == ["100.64.1.8"])
        #expect(try await NameLookup.addresses(of: "[FD7A:115C:A1E0::1]") == ["fd7a:115c:a1e0::1"])
        #expect(try await NameLookup.addresses(of: "::ffff:127.0.0.1") == ["127.0.0.1"])
    }

    @Test func unknownNameThrows() async {
        await #expect(throws: (any Error).self) { _ = try await NameLookup.addresses(of: "no-such-host.invalid.") }
    }

    @Test func blankNamesThrow() async {
        await #expect(throws: (any Error).self) { _ = try await NameLookup.addresses(of: "") }
        await #expect(throws: (any Error).self) { _ = try await NameLookup.addresses(of: "  ") }
    }
}
