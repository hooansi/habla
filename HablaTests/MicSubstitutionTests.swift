import CoreAudio
import XCTest
@testable import Habla

final class MicSubstitutionTests: XCTestCase {

    private func device(_ uid: String, _ name: String, bluetooth: Bool) -> AudioInputDevices.Device {
        AudioInputDevices.Device(
            id: 0, uid: uid, name: name,
            transport: bluetooth ? kAudioDeviceTransportTypeBluetooth : kAudioDeviceTransportTypeBuiltIn)
    }

    private var budsMic: AudioInputDevices.Device { device("AA-BB:input", "Buds", bluetooth: true) }
    private var macMic: AudioInputDevices.Device { device("BuiltInMicrophoneDevice", "MacBook Mic", bluetooth: false) }

    private func decide(enabled: Bool = true,
                        explicitPick: String? = nil,
                        outputIsBluetooth: Bool = true,
                        defaultInputUID: String? = "AA-BB:input",
                        devices: [AudioInputDevices.Device]? = nil,
                        builtIn: String? = "BuiltInMicrophoneDevice") -> MicSubstitution.Decision {
        MicSubstitution.decide(
            enabled: enabled,
            explicitPick: explicitPick,
            outputIsBluetooth: outputIsBluetooth,
            outputName: "Buds",
            defaultInputUID: defaultInputUID,
            inputDevices: devices ?? [budsMic, macMic],
            builtInMicUID: builtIn)
    }

    func testSubstitutesMacMicWhenHeadsetWouldBeMicAndSpeaker() {
        let d = decide()
        XCTAssertTrue(d.substituted)
        XCTAssertEqual(d.useDeviceUID, "BuiltInMicrophoneDevice")
        XCTAssertEqual(d.headsetName, "Buds")
        XCTAssertEqual(d.headsetMicUID, "AA-BB:input")
        XCTAssertEqual(d.headsetBaseUID, "AA-BB")
    }

    func testSettingOffKeepsHeadsetMic() {
        XCTAssertFalse(decide(enabled: false).substituted)
    }

    func testExplicitPickAlwaysWins() {
        XCTAssertFalse(decide(explicitPick: "AA-BB:input").substituted, "User picked the buds mic on purpose")
        XCTAssertFalse(decide(explicitPick: "some-usb-mic").substituted, "User picked another mic; no rule needed")
    }

    func testWiredOutputNeverSubstitutes() {
        XCTAssertFalse(decide(outputIsBluetooth: false).substituted)
    }

    func testNonHeadsetDefaultInputNeverSubstitutes() {
        XCTAssertFalse(decide(defaultInputUID: "BuiltInMicrophoneDevice").substituted,
                       "Already on the Mac mic: nothing to replace")
        XCTAssertFalse(decide(defaultInputUID: "usb-mic",
                              devices: [budsMic, macMic, device("usb-mic", "USB", bluetooth: false)]).substituted)
    }

    func testHeadsetNameMustMatchAndBeBluetooth() {
        let renamed = device("AA-BB:input", "Other Buds", bluetooth: true)
        XCTAssertFalse(decide(devices: [renamed, macMic]).substituted, "Default input is a different headset")
        let wiredTwin = AudioInputDevices.Device(id: 0, uid: "AA-BB:input", name: "Buds",
                                                 transport: kAudioDeviceTransportTypeUSB)
        XCTAssertFalse(decide(devices: [wiredTwin, macMic]).substituted, "Same name but wired: no flip to avoid")
    }

    func testNoBuiltInMicNoSubstitution() {
        XCTAssertFalse(decide(builtIn: nil).substituted)
    }

    func testBaseUIDStripsDirectionSuffix() {
        XCTAssertEqual(MicSubstitution.baseUID("2C-BE-EE-6C-1C-4E:output"), "2C-BE-EE-6C-1C-4E")
        XCTAssertEqual(MicSubstitution.baseUID("2C-BE-EE-6C-1C-4E:input"), "2C-BE-EE-6C-1C-4E")
        XCTAssertEqual(MicSubstitution.baseUID("BuiltInMicrophoneDevice"), "BuiltInMicrophoneDevice")
    }

    @MainActor
    func testSettingDefaultsOnAndPersists() {
        let suite = "com.whoansi.habla.macmic-tests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.useMacMicOnBluetooth, "Mac-mic rule ships on by default")
        settings.useMacMicOnBluetooth = false
        let reloaded = AppSettings(defaults: defaults)
        XCTAssertFalse(reloaded.useMacMicOnBluetooth, "Turning the rule off persists")
    }
}
