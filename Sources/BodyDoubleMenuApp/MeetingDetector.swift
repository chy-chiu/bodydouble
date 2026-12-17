import AppKit
import CoreAudio

/// Meeting mode: on while any app has used a microphone for 10 s, off a minute after it stops.
/// It only takes BodyDouble off your screen (Meep, popups, break overlay) and pauses the timelapse.
/// Site limits, sessions and the quit check stay as they are, so it isn't a way round them.
@MainActor
final class MeetingDetector: ObservableObject {
    @Published private(set) var inMeeting = false
    var onChange: ((Bool) -> Void)?

    private var timer: Timer?
    private var micSince: Date?
    private var micLastSeen: Date?

    static let onAfter: TimeInterval = 10
    static let offAfter: TimeInterval = 60

    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        poll()
    }

    private func poll() {
        let now = Date()
        if Self.microphoneInUse() {
            micSince = micSince ?? now
            micLastSeen = now
        } else {
            micSince = nil
        }
        let next: Bool
        if let since = micSince, now.timeIntervalSince(since) >= Self.onAfter {
            next = true
        } else if inMeeting, let last = micLastSeen, now.timeIntervalSince(last) < Self.offAfter {
            next = true
        } else {
            next = false
        }
        guard next != inMeeting else { return }
        inMeeting = next
        onChange?(next)
    }

    /// Whether any input device is running for any process.
    static func microphoneInUse() -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return false }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else { return false }
        return devices.contains { device in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                     mScope: kAudioObjectPropertyScopeInput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &streamSize) == noErr, streamSize > 0 else { return false }
            var running = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                     mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            var value: UInt32 = 0
            var valueSize = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(device, &running, 0, nil, &valueSize, &value) == noErr && value != 0
        }
    }
}
