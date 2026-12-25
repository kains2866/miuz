//
//  FallbackCoverTemplate.swift
//  miuz
//
//  Deterministic curated cover art templates used whenever a track or album
//  has no real artwork after enrichment. Kept purely at the presentation layer
//  so missing-artwork detection and future enrichment retries remain intact.
//

import Foundation

nonisolated enum FallbackCoverTemplate: Int, CaseIterable, Sendable, Equatable, Hashable {
    case resonanceRipples = 0
    case vinylEclipse
    case harmonicBars
    case horizonMoon
    case prismOrbit
    case bauhausDisc

    struct RGB: Sendable, Equatable, Hashable {
        let red: Double
        let green: Double
        let blue: Double
    }

    struct Palette: Sendable, Equatable, Hashable {
        let backgroundStart: RGB
        let backgroundEnd: RGB
        let primaryAccent: RGB
        let secondaryAccent: RGB
        let highlight: RGB
    }

    nonisolated var palette: Palette {
        switch self {
        case .resonanceRipples:
            return Palette(
                backgroundStart: RGB(red: 0.26, green: 0.30, blue: 0.58),
                backgroundEnd: RGB(red: 0.45, green: 0.55, blue: 0.86),
                primaryAccent: RGB(red: 0.65, green: 0.56, blue: 0.98),
                secondaryAccent: RGB(red: 0.34, green: 0.84, blue: 0.86),
                highlight: RGB(red: 1.00, green: 0.92, blue: 0.86)
            )
        case .vinylEclipse:
            return Palette(
                backgroundStart: RGB(red: 0.86, green: 0.37, blue: 0.35),
                backgroundEnd: RGB(red: 0.95, green: 0.64, blue: 0.38),
                primaryAccent: RGB(red: 0.99, green: 0.86, blue: 0.76),
                secondaryAccent: RGB(red: 0.98, green: 0.52, blue: 0.42),
                highlight: RGB(red: 0.23, green: 0.16, blue: 0.22)
            )
        case .harmonicBars:
            return Palette(
                backgroundStart: RGB(red: 0.12, green: 0.48, blue: 0.50),
                backgroundEnd: RGB(red: 0.28, green: 0.73, blue: 0.69),
                primaryAccent: RGB(red: 0.82, green: 0.98, blue: 0.95),
                secondaryAccent: RGB(red: 0.52, green: 0.90, blue: 0.84),
                highlight: RGB(red: 0.96, green: 1.00, blue: 0.98)
            )
        case .horizonMoon:
            return Palette(
                backgroundStart: RGB(red: 0.18, green: 0.29, blue: 0.52),
                backgroundEnd: RGB(red: 0.50, green: 0.48, blue: 0.78),
                primaryAccent: RGB(red: 0.99, green: 0.88, blue: 0.72),
                secondaryAccent: RGB(red: 0.42, green: 0.64, blue: 0.92),
                highlight: RGB(red: 0.85, green: 0.88, blue: 0.99)
            )
        case .prismOrbit:
            return Palette(
                backgroundStart: RGB(red: 0.56, green: 0.26, blue: 0.44),
                backgroundEnd: RGB(red: 0.91, green: 0.53, blue: 0.49),
                primaryAccent: RGB(red: 0.99, green: 0.82, blue: 0.74),
                secondaryAccent: RGB(red: 0.79, green: 0.48, blue: 0.86),
                highlight: RGB(red: 1.00, green: 0.95, blue: 0.92)
            )
        case .bauhausDisc:
            return Palette(
                backgroundStart: RGB(red: 0.17, green: 0.34, blue: 0.56),
                backgroundEnd: RGB(red: 0.36, green: 0.63, blue: 0.85),
                primaryAccent: RGB(red: 0.92, green: 0.96, blue: 1.00),
                secondaryAccent: RGB(red: 0.97, green: 0.68, blue: 0.52),
                highlight: RGB(red: 0.99, green: 0.97, blue: 0.93)
            )
        }
    }

    /// FNV-1a 64-bit hash over UTF-8 bytes so template selection stays identical
    /// across launches and across TrackRow, MiniPlayer, Queue, and Now Playing.
    nonisolated static func stableHash(for seed: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash
    }

    nonisolated static func template(forSeed seed: String) -> FallbackCoverTemplate {
        let normalized = seed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return .resonanceRipples
        }
        let cases = allCases
        let index = Int(stableHash(for: normalized) % UInt64(cases.count))
        return cases[index]
    }

    nonisolated static func resolvedSeed(trackID: UUID?, fallbackTitle: String? = nil) -> String? {
        if let trackID {
            return trackID.uuidString
        }
        guard let trimmed = fallbackTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        return trimmed
    }
}
