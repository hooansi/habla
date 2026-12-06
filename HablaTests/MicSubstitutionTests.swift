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
        guard case .macMic(let deviceUID, let headset) = decide() else {
            return XCTFail("Expected the Mac mic to stand in")
        }
        XCTAssertEqual(deviceUID, "BuiltInMicrophoneDevice")
        XCTAssertEqual(headset.name, "Buds")
        XCTAssertEqual(headset.micUID, "AA-BB:input")
        XCTAssertEqual(headset.baseUID, "AA-BB")
    }

    func testSettingOffKeepsHeadsetMic() {
        XCTAssertEqual(decide(enabled: false), .normal)
    }

    func testExplicitPickAlwaysWins() {
        XCTAssertEqual(decide(explicitPick: "AA-BB:input"), .normal, "User picked the buds mic on purpose")
        XCTAssertEqual(decide(explicitPick: "some-usb-mic"), .normal, "User picked another mic; no rule needed")
    }

    func testWiredOutputNeverSubstitutes() {
        XCTAssertEqual(decide(outputIsBluetooth: false), .normal)
    }

    func testNonHeadsetDefaultInputNeverSubstitutes() {
        XCTAssertEqual(decide(defaultInputUID: "BuiltInMicrophoneDevice"), .normal,
                       "Already on the Mac mic: nothing to replace")
        XCTAssertEqual(decide(defaultInputUID: "usb-mic",
                              devices: [budsMic, macMic, device("usb-mic", "USB", bluetooth: false)]), .normal)
    }

    func testHeadsetNameMustMatchAndBeBluetooth() {
        let renamed = device("AA-BB:input", "Other Buds", bluetooth: true)
        XCTAssertEqual(decide(devices: [renamed, macMic]), .normal, "Default input is a different headset")
        let wiredTwin = AudioInputDevices.Device(id: 0, uid: "AA-BB:input", name: "Buds",
                                                 transport: kAudioDeviceTransportTypeUSB)
        XCTAssertEqual(decide(devices: [wiredTwin, macMic]), .normal, "Same name but wired: no flip to avoid")
    }

    func testNoBuiltInMicNoSubstitution() {
        XCTAssertEqual(decide(builtIn: nil), .normal)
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
