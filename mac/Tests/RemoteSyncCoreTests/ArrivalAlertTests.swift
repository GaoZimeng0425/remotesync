import Testing
@testable import RemoteSyncCore

/// SPEC §4.3「Mac 的提醒」的三档，和「提示音和 Dock 弹跳」开关的影响
@Suite struct ArrivalAlertTests {
    @Test func watchingTheSameConversationAlertsNothing() {
        #expect(ArrivalAlert.decide(watching: true, sameConversation: true, soundAndBounce: true) == .nothing)
        #expect(ArrivalAlert.decide(watching: true, sameConversation: true, soundAndBounce: false) == .nothing)
    }

    @Test func watchingAnotherConversationOnlyShowsTheBanner() {
        #expect(ArrivalAlert.decide(watching: true, sameConversation: false, soundAndBounce: true) == .banner)
        #expect(ArrivalAlert.decide(watching: true, sameConversation: false, soundAndBounce: false) == .banner)
    }

    @Test func notWatchingRingsAndBouncesWhileTheSwitchIsOn() {
        #expect(ArrivalAlert.decide(watching: false, sameConversation: true, soundAndBounce: true) == .bannerWithSoundAndBounce)
        #expect(ArrivalAlert.decide(watching: false, sameConversation: false, soundAndBounce: true) == .bannerWithSoundAndBounce)
    }

    @Test func switchedOffStillShowsTheBannerWithoutRinging() {
        #expect(ArrivalAlert.decide(watching: false, sameConversation: true, soundAndBounce: false) == .banner)
        #expect(ArrivalAlert.decide(watching: false, sameConversation: false, soundAndBounce: false) == .banner)
    }
}
