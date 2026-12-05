import Foundation
import Testing

/// Deterministic SplitMix64 PRNG for reproducible property-based testing.
/// Set `CHARKLE_PBT_SEED=<UInt64>` in the environment to fuzz with a custom seed
/// or reproduce a counterexample verbatim.
struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextBool(probability: Double = 0.5) -> Bool {
        nextUnitDouble() < probability
    }

    mutating func nextUnitDouble() -> Double {
        Double(next() >> 11) * (1.0 / Double(1 << 53))
    }

    mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
        range.lowerBound + nextUnitDouble() * (range.upperBound - range.lowerBound)
    }

    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        Int.random(in: range, using: &self)
    }

    mutating func pick<T>(_ elements: [T]) -> T {
        precondition(!elements.isEmpty)
        return elements[nextInt(in: 0...(elements.count - 1))]
    }

    mutating func shuffled<T>(_ elements: [T]) -> [T] {
        var copy = elements
        guard copy.count > 1 else { return copy }
        for i in stride(from: copy.count - 1, through: 1, by: -1) {
            let j = nextInt(in: 0...i)
            copy.swapAt(i, j)
        }
        return copy
    }

    mutating func nextASCIIString(lengthRange: ClosedRange<Int>, alphabet: String = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_") -> String {
        let chars = Array(alphabet)
        let len = nextInt(in: lengthRange)
        var out = String()
        out.reserveCapacity(len)
        for _ in 0..<len {
            out.append(pick(chars))
        }
        return out
    }

    mutating func nextUnicodeString(lengthRange: ClosedRange<Int>) -> String {
        let pool: [Character] = [
            "a", "Z", "0", " ", "-", "_", ".", "/", ":",
            "设", "计", "素", "材", "库", "测", "试", "画", "板",
            "Ü", "ü", "é", "É", "ß", "Ω", "ω", "λ",
            "🔥", "🎨", "😀", "🚀", "👩🏽‍💻", "🏳️‍🌈", "✨"
        ]
        let len = nextInt(in: lengthRange)
        var out = String()
        out.reserveCapacity(len)
        for _ in 0..<len {
            out.append(pick(pool))
        }
        return out
    }

    mutating func nextAdversarialDouble() -> Double {
        let specials: [Double] = [
            .nan, .infinity, -.infinity, 0.0, -0.0,
            Double.leastNonzeroMagnitude, -Double.leastNonzeroMagnitude,
            1e-320, -1e-320, 1e-9, -1e-9, 0.5, 1.0, -1.0,
            1e6, -1e6, 1e20, -1e20, Double.greatestFiniteMagnitude
        ]
        if nextBool(probability: 0.45) {
            return pick(specials)
        }
        return nextDouble(in: -10_000...10_000)
    }

    mutating func nextUUID() -> UUID {
        let a = next()
        let b = next()
        return UUID(uuid: (
            UInt8(truncatingIfNeeded: a >> 56),
            UInt8(truncatingIfNeeded: a >> 48),
            UInt8(truncatingIfNeeded: a >> 40),
            UInt8(truncatingIfNeeded: a >> 32),
            UInt8(truncatingIfNeeded: a >> 24),
            UInt8(truncatingIfNeeded: a >> 16),
            UInt8(truncatingIfNeeded: (a >> 8) & 0x0F | 0x40),
            UInt8(truncatingIfNeeded: a),
            UInt8(truncatingIfNeeded: (b >> 56) & 0x3F | 0x80),
            UInt8(truncatingIfNeeded: b >> 48),
            UInt8(truncatingIfNeeded: b >> 40),
            UInt8(truncatingIfNeeded: b >> 32),
            UInt8(truncatingIfNeeded: b >> 24),
            UInt8(truncatingIfNeeded: b >> 16),
            UInt8(truncatingIfNeeded: b >> 8),
            UInt8(truncatingIfNeeded: b)
        ))
    }
}

enum PropertyRunner {
    static func resolvedSeed(default defaultSeed: UInt64) -> UInt64 {
        if let raw = ProcessInfo.processInfo.environment["CHARKLE_PBT_SEED"],
           let parsed = UInt64(raw) {
            return parsed
        }
        return defaultSeed
    }

    static func check(
        _ name: String,
        iterations: Int = 120,
        seed defaultSeed: UInt64,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column,
        _ body: (inout SplitMix64, Int) throws -> Void
    ) rethrows {
        let seed = resolvedSeed(default: defaultSeed)
        var rng = SplitMix64(seed: seed)
        for iteration in 0..<iterations {
            do {
                try body(&rng, iteration)
            } catch {
                Issue.record(
                    "Property '\(name)' threw on iteration \(iteration) (seed=\(seed)): \(error)",
                    sourceLocation: SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column)
                )
                throw error
            }
        }
    }

    static func checkAsync(
        _ name: String,
        iterations: Int = 40,
        seed defaultSeed: UInt64,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column,
        _ body: (inout SplitMix64, Int) async throws -> Void
    ) async rethrows {
        let seed = resolvedSeed(default: defaultSeed)
        var rng = SplitMix64(seed: seed)
        for iteration in 0..<iterations {
            do {
                try await body(&rng, iteration)
            } catch {
                Issue.record(
                    "Async property '\(name)' threw on iteration \(iteration) (seed=\(seed)): \(error)",
                    sourceLocation: SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column)
                )
                throw error
            }
        }
    }
}
