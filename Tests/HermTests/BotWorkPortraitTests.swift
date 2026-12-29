import Testing

@testable import Herm

struct BotWorkPortraitTests {
    @Test func onlyCurrentLiveSessionsConveyAvailability() {
        #expect(BotWorkPortrait.availability(current: false, busy: true) == "Not current")
        #expect(BotWorkPortrait.availability(current: true, busy: nil) == "Not reported")
        #expect(BotWorkPortrait.availability(current: true, busy: false) == "Idle")
        #expect(BotWorkPortrait.availability(current: true, busy: true) == "Busy")
    }
}
