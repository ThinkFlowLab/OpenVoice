import AVFoundation
import Testing
@testable import OpenVoice

struct PCMConverterTests {
    // One converter per stream. Generate planar Float32 input and read the
    // returned wire bytes independently of the converter's format settings.
    private func convert(
        rate: Int, channels: Int = 1, firstChannelOnly: Bool = false,
        frames: Int, blocks: Int = 1, signal: (Int, Int, Double) -> Double
    ) throws -> [Double] {
        let format = try #require(AVAudioFormat(
            standardFormatWithSampleRate: Double(rate), channels: AVAudioChannelCount(channels)
        ))
        let converter = try PCMConverter(from: format, firstChannelOnly: firstChannelOnly)
        let output = converter.outputFormat
        #expect(output.sampleRate == 16_000)
        #expect(output.channelCount == 1)
        #expect(output.commonFormat == .pcmFormatInt16)

        var samples: [Double] = []
        for block in 0..<blocks {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = buffer.frameCapacity
            let planes = try #require(buffer.floatChannelData)
            for channel in 0..<channels {
                for i in 0..<frames {
                    planes[channel][i] = Float(signal(block, channel, Double(i) / Double(rate)))
                }
            }

            let data = try #require(converter.convert(buffer), "block \(block) at \(rate) Hz")
            try #require(!data.isEmpty && data.count.isMultiple(of: 2))
            data.withUnsafeBytes { bytes in
                for offset in stride(from: 0, to: bytes.count, by: 2) {
                    let raw = bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                    samples.append(Double(Int16(littleEndian: raw)) / 32768)
                }
            }
        }

        // Allow 5 ms for priming and retained tail across the entire stream,
        // well below one 1024-frame tap. No extra flush between buffers.
        let expected = frames * blocks * 16_000 / rate
        try #require(abs(samples.count - expected) <= 80, "got \(samples.count), expected \(expected) ± 80")
        return samples
    }

    // Each window contains whole cycles. Project onto both phases so a
    // resampler's phase shift doesn't change the measured peak amplitude.
    private func amplitude(_ hz: Double, in window: ArraySlice<Double>) -> Double {
        var sine = 0.0
        var cosine = 0.0
        for (i, sample) in window.enumerated() {
            let angle = 2 * Double.pi * hz * Double(i) / 16_000
            sine += sample * sin(angle)
            cosine += sample * cos(angle)
        }
        return 2 * hypot(sine, cosine) / Double(window.count)
    }

    private func checkTone(_ hz: Double, in window: ArraySlice<Double>) {
        let peak = amplitude(hz, in: window)
        let power = window.reduce(0.0) { $0 + $1 * $1 } / Double(window.count)
        #expect(abs(peak - 0.5) < 0.05, "\(hz) Hz peak \(peak)")
        // A sine's mean square is half its squared peak.
        #expect(peak * peak / 2 > 0.95 * power, "\(hz) Hz must account for >95% of the power")
    }

    @Test(arguments: [44_100, 48_000])
    func monoPreservesTone(rate: Int) throws {
        let samples = try convert(rate: rate, frames: rate / 10) { _, _, time in
            0.5 * sin(2 * .pi * 700 * time)
        }
        checkTone(700, in: samples[160..<1440])
    }

    @Test(arguments: [false, true])
    func stereoPreservesVoice(firstChannelOnly: Bool) throws {
        let samples = try convert(
            rate: 48_000, channels: 2, firstChannelOnly: firstChannelOnly, frames: 4800
        ) { _, channel, time in
            let marker = channel == 0 ? 900.0 : 1500.0
            return 0.4 * sin(2 * .pi * 500 * time) + 0.2 * sin(2 * .pi * marker * time)
        }
        let window = samples[160..<1440]
        let common = amplitude(500, in: window)
        let left = amplitude(900, in: window)
        let right = amplitude(1500, in: window)
        #expect(abs(common - 0.4) < 0.04)
        let power = window.reduce(0.0) { $0 + $1 * $1 } / Double(window.count)
        #expect((common * common + left * left + right * right) / 2 > 0.95 * power)
        if firstChannelOnly {
            // Voice processing puts the cleaned microphone on channel zero.
            #expect(abs(left - 0.2) < 0.02)
            #expect(right < 0.01)
        } else {
            // Ordinary input may be mapped or mixed. No fixed L/R weights.
            #expect(abs(left + right - 0.2) < 0.04)
        }
    }

    @Test func silenceKeepsItsDuration() throws {
        let samples = try convert(rate: 44_100, frames: 4410) { _, _, _ in 0 }
        let peak = try #require(samples.map { abs($0) }.max())
        #expect(peak <= 4.0 / 32768)
    }

    @Test(arguments: [44_100, 48_000])
    func consecutiveBuffersKeepTheirOrder(rate: Int) throws {
        let tones: [Double] = [400, 1100, 600, 1700, 800, 1300, 500, 1000]
        let samples = try convert(rate: rate, frames: 1024, blocks: tones.count) { block, _, time in
            0.5 * sin(2 * .pi * tones[block] * time)
        }
        for (block, hz) in tones.enumerated() {
            // Locate each 10 ms window by input time, never by returned chunk boundaries.
            let middle = (block * 1024 + 512) * 16_000 / rate
            checkTone(hz, in: samples[(middle - 80)..<(middle + 80)])
        }
    }
}
