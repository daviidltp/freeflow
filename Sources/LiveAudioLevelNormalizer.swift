import Foundation

struct LiveAudioLevelNormalizer {
    private static let minimumRMS: Float = 0.00001
    private static let minSpanDB: Float = 18
    private static let peakHeadroomDB: Float = 8
    /// How far above the noise floor sound must be to count as speech. Room noise stays below it.
    private static let speechGateMarginDB: Float = 12
    private static let minimumVisibleActiveLevel: Float = 0.12
    private static let floorRiseWindowDB: Float = 10
    private static let floorFallBlend: Float = 0.12
    private static let floorRiseBlend: Float = 0.02
    private static let peakAttackBlend: Float = 0.55
    private static let peakReleaseBlend: Float = 0.04
    private static let displayAttackBlend: Float = 0.45
    private static let displayReleaseBlend: Float = 0.12

    private var noiseFloorDB: Float = -55
    private var peakCeilingDB: Float = -37
    private var displayLevel: Float = 0

    mutating func reset() {
        noiseFloorDB = -55
        peakCeilingDB = -37
        displayLevel = 0
    }

    mutating func normalizedLevel(forRMS rms: Float) -> Float {
        // Exact zeros mean the microphone is not delivering sound yet (Bluetooth headsets do this
        // while connecting). Learning them as room noise would make real silence look like speech.
        guard rms > 0 else { return updateDisplayLevel(toward: 0) }

        let levelDB = 20 * log10f(max(rms, Self.minimumRMS))

        updateNoiseFloor(with: levelDB)
        updatePeakCeiling(with: levelDB)

        let speechGateDB = noiseFloorDB + Self.speechGateMarginDB
        guard levelDB >= speechGateDB else { return updateDisplayLevel(toward: 0) }

        // updatePeakCeiling keeps the ceiling above the gate, so the span is never zero.
        let displayCeilingDB = peakCeilingDB + Self.peakHeadroomDB
        let normalized = clamp((levelDB - speechGateDB) / (displayCeilingDB - speechGateDB))
        return updateDisplayLevel(toward: max(normalized, Self.minimumVisibleActiveLevel))
    }

    private mutating func updateDisplayLevel(toward normalized: Float) -> Float {
        let blend = normalized > displayLevel ? Self.displayAttackBlend : Self.displayReleaseBlend
        displayLevel = mix(displayLevel, normalized, blend)
        return displayLevel
    }

    private mutating func updateNoiseFloor(with levelDB: Float) {
        let ceilingLimitedLevel = min(levelDB, peakCeilingDB - Self.minSpanDB)

        if ceilingLimitedLevel <= noiseFloorDB {
            noiseFloorDB = mix(noiseFloorDB, ceilingLimitedLevel, Self.floorFallBlend)
        } else if ceilingLimitedLevel <= noiseFloorDB + Self.floorRiseWindowDB {
            noiseFloorDB = mix(noiseFloorDB, ceilingLimitedLevel, Self.floorRiseBlend)
        }
    }

    private mutating func updatePeakCeiling(with levelDB: Float) {
        let minimumCeiling = noiseFloorDB + Self.minSpanDB

        if levelDB >= peakCeilingDB {
            peakCeilingDB = mix(peakCeilingDB, levelDB, Self.peakAttackBlend)
        } else {
            peakCeilingDB = mix(peakCeilingDB, max(levelDB, minimumCeiling), Self.peakReleaseBlend)
        }

        peakCeilingDB = max(peakCeilingDB, minimumCeiling)
    }

    private func mix(_ current: Float, _ target: Float, _ blend: Float) -> Float {
        current + (target - current) * blend
    }

    private func clamp(_ value: Float) -> Float {
        min(max(value, 0), 1)
    }
}
