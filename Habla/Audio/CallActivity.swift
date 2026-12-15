import AppKit
import CoreAudio
import Foundation

/// Detection of another app that captures the microphone now.
///
/// A call app (FaceTime, Zoom, Teams, a browser call) holds the input
/// route with a voice unit. That unit sets the route format for the
/// call. The plain engine input node opens the system default first
/// and caches that format, so an engine arm during a call can fail on
/// the cached format or deliver silence. The app states this in its
/// mic-health advice: a call app may hold the mic and lower the level.
///
/// Rule for a dictation that starts during a call:
/// - Capture with the bare HAL unit (`DirectInput`). It binds the
///   device itself and reads the real format. It has no cached format.
/// - Leave playback alone. Send no media key. Engage no muffle. The
///   key can land on the call. The muffle tap dulls the far end.
enum CallActivity {

    /// One process row from the HAL process list.
    struct ProcessCapture: Equatable {
        var pid: pid_t
        var bundleID: String?
        var runningInput: Bool
    }

    /// What one dictation does when it starts.
    struct Plan: Equatable {
        /// Bind the mic with `DirectInput` before the engine path.
        var preferDirectCapture: Bool
        /// Skip the media pause and the muffle for this session.
        var suppressPlaybackInterference: Bool
    }

    /// The plan for a dictation start. A shared mic gets direct
    /// capture and no playback change. A free mic keeps normal start.
    static func plan(otherCaptureActive: Bool) -> Plan {
        Plan(preferDirectCapture: otherCaptureActive,
             suppressPlaybackInterference: otherCaptureActive)
    }

    /// True when a process other than this app captures input now.
    static func otherCaptureActive(processes: [ProcessCapture], ownPID: pid_t) -> Bool {
        processes.contains { $0.pid != ownPID && $0.runningInput }
    }

    /// Bundle IDs of the other processes that capture input now.
    /// The start log names them. Test code passes made-up rows.
    static func otherCapturingBundles(processes: [ProcessCapture], ownPID: pid_t) -> [String] {
        processes.filter { $0.pid != ownPID && $0.runningInput }
            .map { $0.bundleID ?? "pid \($0.pid)" }
            .sorted()
    }

    /// True when another app captures the microphone at this moment.
    /// Read the HAL process list at dictation start only. The read is
    /// a set of fast property calls, the same list `MediaPauser` reads
    /// for output.
    static func isOtherAppCapturingInput() -> Bool {
        otherCaptureActive(processes: liveCaptures(),
                           ownPID: pid_t(ProcessInfo.processInfo.processIdentifier))
    }

    /// Names of the other apps that capture the microphone now.
    static func otherAppNames() -> [String] {
        otherCapturingBundles(processes: liveCaptures(),
                              ownPID: pid_t(ProcessInfo.processInfo.processIdentifier))
    }

    /// Every process that renders or captures audio, with its input
    /// state. An unreadable list gives no rows: the caller then keeps
    /// the normal start path.
    static func liveCaptures() -> [ProcessCapture] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                         &size, &processes) == noErr else { return [] }
        return processes.compactMap { process in
            guard let pid = processPID(process) else { return nil }
            return ProcessCapture(
                pid: pid,
                bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                runningInput: processRunning(process, selector: kAudioProcessPropertyIsRunningInput))
        }
    }

    private static func processPID(_ process: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &pid) == noErr,
              pid != 0 else { return nil }
        return pid
    }

    private static func processRunning(_ process: AudioObjectID, selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }
}
