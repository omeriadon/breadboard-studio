import Foundation

public struct SpectrumBin: Equatable, Sendable {
    public var frequencyHz: Double
    public var magnitudeDB: Double
    /// Peak amplitude of a sine at this frequency.
    public var amplitudeV: Double
}

public struct SpectrumResult: Equatable, Sendable {
    public var bins: [SpectrumBin]
    /// Frequency of the strongest component above DC, or 0 for a flat signal.
    public var fundamentalHz: Double
    public var peakMagnitudeDB: Double
    /// Harmonic distortion relative to the fundamental, from the harmonics below Nyquist.
    public var thdPercent: Double
}

/// Hann-windowed radix-2 FFT of oscilloscope history.
public enum SpectrumAnalyzer {
    private static let minimumSamples = 8
    private static let silence = 1e-6

    /// Analyses the newest samples of one probe, using the largest power of two that fits.
    /// The samples are assumed to be evenly spaced. Returns `nil` with fewer than eight samples.
    public static func analyze(history: [OscilloscopeSample], probeID: UUID, maximumSize: Int = 4096) -> SpectrumResult? {
        let points = history.compactMap { sample in
            sample.values[probeID].map { (time: sample.time, value: $0) }
        }
        var size = 1
        while size * 2 <= min(points.count, maximumSize) {
            size *= 2
        }
        guard size >= minimumSamples else {
            return nil
        }
        let recent = Array(points.suffix(size))
        let span = recent[size - 1].time - recent[0].time
        guard span > 0 else {
            return nil
        }
        let sampleRate = Double(size - 1) / span

        // The mean is removed first so that DC does not leak into the low bins.
        let mean = recent.reduce(0) { $0 + $1.value } / Double(size)
        var real = [Double](repeating: 0, count: size)
        var imaginary = [Double](repeating: 0, count: size)
        var windowSum = 0.0
        for index in 0..<size {
            let window = 0.5 - 0.5 * cos(2 * .pi * Double(index) / Double(size))
            windowSum += window
            real[index] = (recent[index].value - mean) * window
        }
        transform(&real, &imaginary)

        let resolution = sampleRate / Double(size)
        let amplitudes = (0...(size / 2)).map { index -> Double in
            if index == 0 {
                return abs(mean)
            }
            let magnitude = hypot(real[index], imaginary[index]) / windowSum
            return index == size / 2 ? magnitude : 2 * magnitude
        }
        let bins = amplitudes.enumerated().map { index, amplitude in
            SpectrumBin(frequencyHz: Double(index) * resolution, magnitudeDB: decibels(amplitude), amplitudeV: amplitude)
        }

        guard let peak = (1..<amplitudes.count).max(by: { amplitudes[$0] < amplitudes[$1] }),
              amplitudes[peak] > silence else {
            return SpectrumResult(bins: bins, fundamentalHz: 0, peakMagnitudeDB: decibels(0), thdPercent: 0)
        }

        // A parabola through the log magnitudes places the peak between bins.
        var offset = 0.0
        if peak > 1 && peak < amplitudes.count - 1 {
            let left = log(max(amplitudes[peak - 1], 1e-15))
            let centre = log(amplitudes[peak])
            let right = log(max(amplitudes[peak + 1], 1e-15))
            let curve = left - 2 * centre + right
            if curve < 0 {
                offset = min(max(0.5 * (left - right) / curve, -0.5), 0.5)
            }
        }
        let fundamentalBin = Double(peak) + offset

        // Power in the window's main lobe around a harmonic.
        let reach = max(min(2, Int(fundamentalBin / 2)), 0)
        func power(_ centre: Int) -> Double {
            (max(centre - reach, 1)...min(centre + reach, amplitudes.count - 1)).reduce(0) {
                $0 + amplitudes[$1] * amplitudes[$1]
            }
        }
        var harmonics = 0.0
        var order = 2
        while Int((fundamentalBin * Double(order)).rounded()) < amplitudes.count {
            harmonics += power(Int((fundamentalBin * Double(order)).rounded()))
            order += 1
        }

        return SpectrumResult(
            bins: bins,
            fundamentalHz: fundamentalBin * resolution,
            peakMagnitudeDB: decibels(amplitudes[peak]),
            thdPercent: 100 * (harmonics / power(peak)).squareRoot()
        )
    }

    /// In-place iterative Cooley-Tukey transform. The count must be a power of two.
    static func transform(_ real: inout [Double], _ imaginary: inout [Double]) {
        let size = real.count
        var reversed = 0
        for index in 1..<max(size, 1) {
            var bit = size >> 1
            while reversed & bit != 0 {
                reversed ^= bit
                bit >>= 1
            }
            reversed |= bit
            if index < reversed {
                real.swapAt(index, reversed)
                imaginary.swapAt(index, reversed)
            }
        }
        var length = 2
        while length <= size {
            let angle = -2 * Double.pi / Double(length)
            for start in stride(from: 0, to: size, by: length) {
                for k in 0..<(length / 2) {
                    let cosine = cos(angle * Double(k))
                    let sine = sin(angle * Double(k))
                    let even = start + k
                    let odd = even + length / 2
                    let r = real[odd] * cosine - imaginary[odd] * sine
                    let i = real[odd] * sine + imaginary[odd] * cosine
                    real[odd] = real[even] - r
                    imaginary[odd] = imaginary[even] - i
                    real[even] += r
                    imaginary[even] += i
                }
            }
            length *= 2
        }
    }

    private static func decibels(_ amplitude: Double) -> Double {
        20 * log10(max(amplitude, 1e-12))
    }
}
