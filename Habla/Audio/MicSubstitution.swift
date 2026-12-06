import Foundation

/// The Mac-microphone rule for Bluetooth headsets.
///
/// Opening a Bluetooth headset's own microphone drops the headset from its music
/// link to its voice link, and everything the user hears turns to phone quality.
/// If Habla listens through the Mac's built-in microphone instead, the headset
/// mic never opens, the music link never drops, and playback keeps full quality
/// with no filtering at all. The rule fires only when the headset would otherwise
/// be both speaker and microphone; any other setup keeps the normal mic choice.
enum MicSubstitution {

    /// The headset whose mic the rule stands aside for.
    struct Headset: Equatable {
        /// Display name, for the panel note and the switch-back offer.
        var name: String
        /// The headset mic's UID, so "use the earbuds instead" is one assignment.
        var micUID: String
        /// Base UID shared by the headset's input and output (dismissal key).
        var baseUID: String
    }

    /// What one dictation should record from. Two cases, no other combination
    /// exists: either the normal selection runs, or the Mac mic stands in for
    /// one named headset.
    enum Decision: Equatable {
        case normal
        case macMic(deviceUID: String, headset: Headset)
    }

    /// A Bluetooth audio device's base UID: the MAC both halves share, without
    /// the CoreAudio ":input" / ":output" suffix. "2C-BE-EE-6C-1C-4E:output"
    /// becomes "2C-BE-EE-6C-1C-4E". Other UID forms pass through unchanged.
    static func baseUID(_ uid: String) -> String {
        for suffix in [":input", ":output"] where uid.hasSuffix(suffix) {
            return String(uid.dropLast(suffix.count))
        }
        return uid
    }

    /// The pure decision, split out for tests. All inputs are plain facts.
    static func decide(enabled: Bool,
                       explicitPick: String?,
                       outputIsBluetooth: Bool,
                       outputName: String?,
                       defaultInputUID: String?,
                       inputDevices: [AudioInputDevices.Device],
                       builtInMicUID: String?) -> Decision {
        let none = Decision.normal
        guard enabled, outputIsBluetooth, explicitPick == nil,
              let outputName, let defaultInputUID, let builtInMicUID else { return none }
        // The system default input must BE the headset's mic: same name, Bluetooth.
        guard let headsetMic = inputDevices.first(where: {
            $0.uid == defaultInputUID && $0.name == outputName && $0.isBluetooth
        }) else { return none }
        guard headsetMic.uid != builtInMicUID else { return none }
        return .macMic(deviceUID: builtInMicUID,
                       headset: Headset(name: outputName, micUID: headsetMic.uid,
                                        baseUID: baseUID(headsetMic.uid)))
    }

    /// Survey the live devices and decide for the next dictation.
    @MainActor
    static func decideNow(enabled: Bool, explicitPick: String?) -> Decision {
        let output = SystemMuffle.defaultOutput()
        return decide(enabled: enabled,
                      explicitPick: explicitPick,
                      outputIsBluetooth: output?.isBluetooth ?? false,
                      outputName: output?.name,
                      defaultInputUID: AudioInputDevices.defaultInputUID(),
                      inputDevices: AudioInputDevices.all(),
                      builtInMicUID: AudioInputDevices.builtInMicrophone()?.uid)
    }
}
