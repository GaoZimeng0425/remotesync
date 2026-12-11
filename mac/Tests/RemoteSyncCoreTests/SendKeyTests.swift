import Testing
@testable import RemoteSyncCore

/// SPEC §5.5「发送键」的判断，与 Android 的同一组用例
@Suite struct SendKeyTests {
    @Test func sendsFollowsTheSharedTable() {
        #expect(!SendKey.sends(enterToSend: false, command: false, shift: false, composing: false))
        #expect(!SendKey.sends(enterToSend: false, command: false, shift: true, composing: false))
        #expect(SendKey.sends(enterToSend: true, command: false, shift: false, composing: false))
        #expect(!SendKey.sends(enterToSend: true, command: false, shift: true, composing: false))
        #expect(!SendKey.sends(enterToSend: true, command: false, shift: false, composing: true))
        #expect(!SendKey.sends(enterToSend: true, command: false, shift: true, composing: true))
        #expect(SendKey.sends(enterToSend: false, command: true, shift: false, composing: false))
        #expect(SendKey.sends(enterToSend: true, command: true, shift: false, composing: false))
        #expect(SendKey.sends(enterToSend: true, command: true, shift: true, composing: false))
        #expect(!SendKey.sends(enterToSend: true, command: true, shift: false, composing: true))
    }

    @Test func isReturnKnowsBothReturnKeys() {
        #expect(SendKey.isReturn(keyCode: 36))
        #expect(SendKey.isReturn(keyCode: 76))
        #expect(!SendKey.isReturn(keyCode: 9))
        #expect(!SendKey.isReturn(keyCode: 18))
    }
}
