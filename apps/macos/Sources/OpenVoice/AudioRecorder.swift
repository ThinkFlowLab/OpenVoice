import AVFoundation

/// Records straight to a 16kHz mono 16-bit WAV file — the format the
/// host's /v1/speakers enrolment endpoint expects. The actual hands-free
/// dictation path doesn't use this (it streams continuously via
/// PCMStreamer instead); this is only for the one-shot ~10s recording
/// SettingsView's speaker-enrolment flow needs.
///
/// Needs microphone permission (`NSMicrophoneUsageDescription` in
/// Info.plist); macOS shows the system prompt automatically the first time
/// `start()` is called.
final class AudioRecorder {
    private var recorder: AVAudioRecorder?
    private var currentURL: URL?

    /// Starts recording to a fresh temp file. Throws if the recorder
    /// couldn't be created (e.g. mic permission denied).
    func start() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
        ]

        let newRecorder = try AVAudioRecorder(url: url, settings: settings)
        newRecorder.prepareToRecord()
        guard newRecorder.record() else {
            throw NSError(
                domain: "OpenVoice.AudioRecorder",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "AVAudioRecorder refused to start recording"]
            )
        }

        recorder = newRecorder
        currentURL = url
    }

    /// Stops recording and returns the file it wrote to, or `nil` if
    /// nothing was recording. Caller is responsible for deleting the file
    /// once it's done with it.
    func stop() -> URL? {
        recorder?.stop()
        let url = currentURL
        recorder = nil
        currentURL = nil
        return url
    }
}
