import AVFoundation
import Testing
@testable import OpenVoice

struct PCMConverterTests {
    // One converter per stream. Generate planar Float32 input and read the
    // returned wire bytes independently of the converter's format settings.
    private func convert(
        rate: Int, channels: Int = 1, firstChannelOnly: Bool = false,
        frames: Int, chunk: Int = 1024, signal: (Int, Int) -> Double
    ) throws -> [Double] {
        let format = try #require(AVAudioFormat(
            standardFormatWithSampleRate: Double(rate), channels: AVAudioChannelCount(channels)
        ))
        let converter = try PCMConverter(from: format, firstChannelOnly: firstChannelOnly)
        let output = converter.outputFormat
        #expect(output.sampleRate == 16_000)
        #expect(output.channelCount == 1)
        #expect(output.commonFormat == .pcmFormatInt16)
        #expect(output.isInterleaved)

        var samples: [Double] = []
        var offsets: [Int] = []
        for start in stride(from: 0, to: frames, by: chunk) {
            let count = min(chunk, frames - start)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = buffer.frameCapacity
            let planes = try #require(buffer.floatChannelData)
            for channel in 0..<channels {
                for i in 0..<count {
                    planes[channel][i] = Float(signal(channel, start + i))
                }
            }

            let data = try #require(converter.convert(buffer), "input offset \(start) at \(rate) Hz")
            try #require(!data.isEmpty && data.count.isMultiple(of: 2))
            data.withUnsafeBytes { bytes in
                for offset in stride(from: 0, to: bytes.count, by: 2) {
                    let raw = bytes.loadUnaligned(fromByteOffset: offset, as: Int16.self)
                    samples.append(Double(Int16(littleEndian: raw)) / 32768)
                }
            }
            offsets.append(samples.count - (start + count) * 16_000 / rate)
        }

        // No flush at Stop. Allow 2 ms total latency and 1 ms variation in
        // cumulative offset across the stream, independent of block count.
        let expected = frames * 16_000 / rate
        let low = try #require(offsets.min())
        let high = try #require(offsets.max())
        #expect(abs(samples.count - expected) <= 32, "got \(samples.count), expected \(expected)")
        #expect(high - low <= 16, "cumulative offsets \(low)...\(high) at \(rate) Hz, chunk \(chunk)")
        return samples
    }

    private func window(_ samples: [Double], _ range: Range<Int>) throws -> ArraySlice<Double> {
        try #require(range.lowerBound >= 0 && range.upperBound <= samples.count && !range.isEmpty,
                     "need \(range), got \(samples.count) samples")
        return samples[range]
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

    @Test(arguments: [44_100, 48_000], [512, 1024])
    func monoPreservesTone(rate: Int, chunk: Int) throws {
        let samples = try convert(rate: rate, frames: rate / 10, chunk: chunk) { _, frame in
            0.5 * sin(2 * .pi * 700 * Double(frame) / Double(rate))
        }
        checkTone(700, in: try window(samples, 160..<1440))
    }

    @Test(arguments: [44_100, 48_000])
    func streamingLengthStaysBounded(rate: Int) throws {
        var counts: [Int] = []
        for chunk in [512, 1024] {
            let samples = try convert(rate: rate, frames: rate * 10, chunk: chunk) { _, frame in
                0.5 * sin(2 * .pi * 700 * Double(frame) / Double(rate))
            }
            counts.append(samples.count)
            checkTone(700, in: try window(samples, 158_560..<159_840))
        }
        #expect(abs(counts[0] - counts[1]) <= 16)
    }

    @Test(arguments: [44_100, 48_000], [false, true])
    func stereoPreservesVoice(rate: Int, firstChannelOnly: Bool) throws {
        let samples = try convert(
            rate: rate, channels: 2, firstChannelOnly: firstChannelOnly, frames: rate
        ) { channel, frame in
            let time = Double(frame) / Double(rate)
            let marker = channel == 0 ? 900.0 : 1500.0
            return 0.4 * sin(2 * .pi * 500 * time) + 0.2 * sin(2 * .pi * marker * time)
        }
        let steady = try window(samples, 160..<14_560)
        let common = amplitude(500, in: steady)
        let left = amplitude(900, in: steady)
        let right = amplitude(1500, in: steady)
        #expect(abs(common - 0.4) < 0.04)
        if firstChannelOnly {
            // Voice processing explicitly maps the cleaned microphone to channel zero.
            #expect(abs(left - 0.2) < 0.02)
            #expect(right < 0.01)
        } else {
            // A channel selection or a normalized mix preserves the sum of the
            // two distinct marker amplitudes, regardless of the relative weights.
            #expect(abs(left + right - 0.2) < 0.02)
        }
        let power = steady.reduce(0.0) { $0 + $1 * $1 } / Double(steady.count)
        let markerPower = left * left + (firstChannelOnly ? 0 : right * right)
        #expect((common * common + markerPower) / 2 > 0.95 * power)
    }

    @Test(arguments: [44_100, 48_000])
    func silenceKeepsItsDuration(rate: Int) throws {
        let samples = try convert(rate: rate, frames: rate / 10) { _, _ in 0 }
        let peak = try #require(samples.map { abs($0) }.max())
        #expect(peak <= 4.0 / 32768)
    }

    @Test(arguments: [44_100, 48_000])
    func consecutiveBuffersKeepTheirOrder(rate: Int) throws {
        let tones: [Double] = [400, 1100, 600, 1700, 800, 1300, 500, 1000]
        let samples = try convert(rate: rate, frames: 1024 * tones.count) { _, frame in
            let hz = tones[frame / 1024]
            return 0.5 * sin(2 * .pi * hz * Double(frame) / Double(rate))
        }
        for (block, hz) in tones.enumerated() {
            // Locate each 10 ms window by input time, never by returned chunk boundaries.
            let middle = (block * 1024 + 512) * 16_000 / rate
            checkTone(hz, in: try window(samples, (middle - 80)..<(middle + 80)))
        }
    }
}
