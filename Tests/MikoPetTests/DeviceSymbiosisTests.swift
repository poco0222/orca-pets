import CoreAudio
import Foundation
@testable import MikoPet
import MikoPetCore
import Testing

@Suite("Device signals and greetings")
struct DeviceSymbiosisTests {
    @Test func onlyExplicitBatteryToACRecoveryCounts() {
        let low = PowerSourceSnapshot(hasBattery: true, isOnACPower: false, batteryPercent: 19)
        let plugged = PowerSourceSnapshot(hasBattery: true, isOnACPower: true, batteryPercent: 5)
        #expect(low.isLowBattery)
        let others: [PowerSourceSnapshot] = [
            .neutral, plugged, .init(hasBattery: true, isOnACPower: nil, batteryPercent: 5),
            .init(hasBattery: true, isOnACPower: false, batteryPercent: nil),
            .init(hasBattery: false, isOnACPower: false, batteryPercent: 1),
            .init(hasBattery: true, isOnACPower: false, batteryPercent: 20)
        ]
        for other in others {
            #expect(!other.isLowBattery)
            var tracker = PowerSignalTracker()
            #expect(tracker.update(other) == false)
            #expect(tracker.update(low) == false)
            #expect(tracker.update(other) == (other == plugged))
            #expect(tracker.update(plugged) == false)
            #expect(tracker.current == plugged)
        }
    }

    @Test func sustainedAudioNeedsTenUninterruptedSeconds() {
        var tracker = AudioActivityTracker()
        #expect(!tracker.isSustainedActive(now: 100))
        tracker.update(isRunningSomewhere: true, now: 100)
        tracker.update(isRunningSomewhere: true, now: 106)
        #expect(tracker.activeSince == 100 && !tracker.isSustainedActive(now: 109.999))
        #expect(tracker.isSustainedActive(now: 110))
        tracker.update(isRunningSomewhere: false, now: 111)
        #expect(!tracker.isSustainedActive(now: 120) && tracker.activeSince == nil)
        tracker.update(isRunningSomewhere: true, now: 130)
        tracker.reset()
        #expect(!tracker.isSustainedActive(now: 10_000))
        tracker.update(isRunningSomewhere: true, now: 10_000)
        tracker.setEnabled(false)
        tracker.update(isRunningSomewhere: true, now: 11_000)
        tracker.setEnabled(true)
        #expect(!tracker.isRunningSomewhere && tracker.activeSince == nil)
    }

    @Test func greetingsUseWallTimeAndBothDatesInTheCurrentTimezone() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let date = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 1)))
        let stored = date.timeIntervalSince1970
        func greeting(_ offset: TimeInterval, _ zone: Int) throws -> PresenceGreeting {
            var calendar = utc
            calendar.timeZone = try #require(TimeZone(secondsFromGMT: zone * 3600))
            return PresenceGreetingEvaluator.evaluate(lastVisibleTimestamp: stored, lastVisibleDayKey: "1900-01-01",
                now: date.addingTimeInterval(offset), calendar: calendar)
        }
        #expect(PresenceGreetingEvaluator.evaluate(lastVisibleTimestamp: nil, now: date) == .dailyGreeting)
        #expect(try greeting(-1, 0) == .none)
        #expect(try greeting(0, 0) == .none)
        #expect(try greeting(12 * 3600, 8) == .none)
        #expect(try greeting(12 * 3600, -8) == .dailyGreeting)
        #expect(try greeting(47 * 3600 + 3599, 8) == .dailyGreeting)
        #expect(try greeting(48 * 3600, -8) == .reunion)
        let day = PresenceGreetingEvaluator.localDayKey(for: date, calendar: utc)
        #expect(day == "2026-12-03")
        #expect(PresenceGreetingEvaluator.evaluate(lastVisibleTimestamp: nil, lastVisibleDayKey: day, now: date, calendar: utc) == .none)
        #expect(PresenceGreetingEvaluator.evaluate(lastVisibleTimestamp: nil, lastVisibleDayKey: "2020-01-01",
                                                   now: date, calendar: utc) == .dailyGreeting)
    }
}

// CoreAudio accepts an unmatched removal without an error. The fake HAL mirrors that identity check.
@MainActor
private enum TestAudioHAL {
    static var listeners: [AudioObjectID: AudioOutputMonitor.Listener] = [:]

    static let add: AudioOutputMonitor.ListenerOperation = { object, _, _, block in
        listeners[object] = block
        return noErr
    }

    static let remove: AudioOutputMonitor.ListenerOperation = { object, _, _, block in
        if let original = listeners[object], (original as AnyObject) === (block as AnyObject) {
            listeners[object] = nil
        }
        return noErr
    }
}

extension DeviceSymbiosisTests {
    @MainActor @Test func switchingOutputsAndStoppingRemovesTheRegisteredBlocks() throws {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var output: AudioObjectID = 11
        var samples: [Bool] = []
        let monitor = AudioOutputMonitor(addListener: TestAudioHAL.add, removeListener: TestAudioHAL.remove) { object, _ in
            object == system ? output : 1
        }
        monitor.onChange = { samples.append($0) }
        defer { monitor.stop(); TestAudioHAL.listeners.removeAll() }

        // Include two start/stop cycles, and a switch back to a previously observed device.
        for _ in 0..<2 {
            monitor.start()
            monitor.start()
            #expect(Set(TestAudioHAL.listeners.keys) == [system, output])
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            for next: AudioObjectID in [22, 11] {
                let oldDeviceCallback = try #require(TestAudioHAL.listeners[output])
                output = next
                TestAudioHAL.listeners[system]?(1, &address)
                #expect(Set(TestAudioHAL.listeners.keys) == [system, next])
                let before = samples.count
                oldDeviceCallback(1, &address)
                #expect(samples.count == before)
            }
            monitor.stop()
            #expect(TestAudioHAL.listeners.isEmpty)
        }
    }
}
