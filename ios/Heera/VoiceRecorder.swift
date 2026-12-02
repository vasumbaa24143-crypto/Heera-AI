import AVFoundation
import Foundation

/// Records a voice note as 16 kHz mono WAV, which every transcription service Heera uses
/// (Groq Whisper, Gemini, Sarvam) accepts. A minute is about 2 MB.
@MainActor
final class VoiceRecorder: NSObject, ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var elapsed: TimeInterval = 0

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var fileURL: URL?

    static let maxDuration: TimeInterval = 10 * 60

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start() async throws {
        guard await requestPermission() else {
            throw RecorderError.noPermission
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try session.setActive(true)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-\(UUID().uuidString).wav")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let r = try AVAudioRecorder(url: url, settings: settings)
        guard r.record(forDuration: Self.maxDuration) else { throw RecorderError.couldNotStart }
        recorder = r
        fileURL = url
        elapsed = 0
        isRecording = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let r = self.recorder else { return }
                self.elapsed = r.currentTime
            }
        }
    }

    /// Stops and returns the recording (nil if it was too short to hold anything).
    func stop() -> Data? {
        timer?.invalidate()
        timer = nil
        let duration = recorder?.currentTime ?? 0
        recorder?.stop()
        recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        defer { discardFile() }
        guard duration >= 0.5 || elapsed >= 0.5, let url = fileURL else { return nil }
        return try? Data(contentsOf: url)
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        discardFile()
    }

    private func discardFile() {
        if let url = fileURL { try? FileManager.default.removeItem(at: url) }
        fileURL = nil
    }

    enum RecorderError: LocalizedError {
        case noPermission, couldNotStart
        var errorDescription: String? {
            switch self {
            case .noPermission: return "Heera needs microphone access for voice notes. Turn it on in Settings › Heera."
            case .couldNotStart: return "Couldn't start recording."
            }
        }
    }
}
