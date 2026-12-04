import AVFoundation

/// Captures the microphone continuously and emits 16 kHz mono Int16 PCM
/// chunks — the exact format host/sessions/vad.py's Silero VAD and ASR
/// expect over `/v1/listen`. Unlike AudioRecorder (which writes one WAV
/// file per recording, used only for the speaker-enrolment flow), this
/// never stops between sentences: the host's own VAD finds the sentence
/// boundaries from one continuous stream.
final class PCMStreamer {
    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!

    func start(onChunk: @escaping (Data) -> Void) throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw NSError(domain: "OpenVoice.PCMStreamer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Couldn't build an audio converter for the input format."])
        }
        self.converter = converter

        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self, let data = self.convert(buffer) else { return }
            onChunk(data)
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter = nil
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        guard let converter else { return nil }
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }

        var error: NSError?
        var consumed = false
        converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        if let error {
            print("[OpenVoice] PCMStreamer convert error: \(error)")
            return nil
        }
        guard let channelData = outBuffer.int16ChannelData else { return nil }
        let frameCount = Int(outBuffer.frameLength)
        guard frameCount > 0 else { return nil }
        return Data(bytes: channelData[0], count: frameCount * MemoryLayout<Int16>.size)
    }
}
