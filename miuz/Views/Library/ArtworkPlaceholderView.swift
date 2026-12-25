//
//  ArtworkPlaceholderView.swift
//  myPlayer2
//
//  miuz - Unified Artwork Placeholder View
//  Provides a consistent placeholder style across the app for missing/empty artwork,
//  plus deterministic abstract cover templates when a track or album has no artwork.
//

import SwiftUI

/// Unified placeholder view for artwork across the app.
/// Renders a deterministic curated cover template when `templateSeed` is supplied,
/// or a quiet neutral/theme surface while loading or when no track is present.
struct ArtworkPlaceholderView: View {

    // MARK: - Configuration

    let size: CGFloat
    let cornerRadius: CGFloat
    let clipShape: ArtworkPlaceholderClipShape
    let iconSize: CGFloat
    let iconOpacity: Double
    let isGrayscale: Bool
    let themeColor: Color?
    let templateSeed: String?

    // MARK: - Environment

    @Environment(\.colorScheme) private var colorScheme


    /// Creates a unified artwork placeholder view.
    /// - Parameters:
    ///   - size: The width/height of the placeholder
    ///   - cornerRadius: Corner radius for rounded rectangle shapes
    ///   - clipShape: The clip shape style (.rounded, .continuous, .circle)
    ///   - iconSize: Size of the music note icon (nil = proportional to size)
    ///   - iconOpacity: Opacity of the icon (0.0-1.0)
    ///   - isGrayscale: Whether to apply grayscale (for missing tracks)
    ///   - themeColor: Optional explicit theme color (nil = use ThemeStore.accentColor)
    ///   - templateSeed: Optional deterministic seed; when non-empty, renders a curated cover template
    init(
        size: CGFloat,
        cornerRadius: CGFloat? = nil,
        clipShape: ArtworkPlaceholderClipShape = .continuous,
        iconSize: CGFloat? = nil,
        iconOpacity: Double = 0.8,
        isGrayscale: Bool = false,
        themeColor: Color? = nil,
        templateSeed: String? = nil
    ) {
        self.size = size
        self.cornerRadius = cornerRadius ?? (size * 0.15)
        self.clipShape = clipShape
        self.iconSize = iconSize ?? max(12, size * 0.35)
        self.iconOpacity = iconOpacity
        self.isGrayscale = isGrayscale
        self.themeColor = themeColor
        let trimmedSeed = templateSeed?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.templateSeed = (trimmedSeed?.isEmpty == false) ? trimmedSeed : nil
    }


    var body: some View {
        applyClipShape(to: placeholderContent
            .frame(width: size, height: size))
            .grayscale(isGrayscale ? 1.0 : 0.0)
    }

    // MARK: - Content

    @ViewBuilder
    private var placeholderContent: some View {
        if let templateSeed {
            FallbackCoverTemplateArtView(
                template: FallbackCoverTemplate.template(forSeed: templateSeed),
                size: size
            )
        } else {
            ZStack {
                // Background
                themeBackgroundColor
                    .frame(width: size, height: size)

                // Music note icon - only rendered when iconOpacity > 0
                if iconOpacity > 0 {
                    Image(systemName: "music.note")
                        .font(.system(size: iconSize, weight: .medium))
                        .foregroundStyle(iconColor)
                        .opacity(iconOpacity)
                }
            }
        }
    }

    // MARK: - Clip Shape Modifier

    @ViewBuilder
    private func applyClipShape<Content: View>(to content: Content) -> some View {
        switch clipShape {
        case .rounded:
            content.clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        case .continuous:
            content.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        case .circle:
            content.clipShape(Circle())
        }
    }

    // MARK: - Colors

    /// The background color - uses theme accent color from ThemeStore or explicit themeColor
    private var themeBackgroundColor: Color {
        if let themeColor {
            return themeColor
        }
        let baseColor = ThemeStore.shared.accentColor
        return baseColor.opacity(colorScheme == .dark ? 0.6 : 0.5)
    }

    /// Icon color - white with adaptive opacity for contrast
    private var iconColor: Color {
        Color.white
    }

    // MARK: - Convenience Presets

    /// Small placeholder for track rows (curated template when seed is provided, quiet skeleton otherwise).
    static func trackRow(
        isGrayscale: Bool = false,
        themeColor: Color? = nil,
        templateSeed: String? = nil
    ) -> ArtworkPlaceholderView {
        ArtworkPlaceholderView(
            size: Constants.Layout.TrackRow.artworkSize,
            cornerRadius: Constants.Layout.TrackRow.artworkCornerRadius,
            clipShape: .rounded,
            iconSize: 14,
            iconOpacity: 0.0,
            isGrayscale: isGrayscale,
            themeColor: themeColor ?? Color.primary.opacity(0.04),
            templateSeed: templateSeed
        )
    }

    /// Medium placeholder for mini player (36x36)
    static func miniPlayer(
        themeColor: Color? = nil,
        templateSeed: String? = nil
    ) -> ArtworkPlaceholderView {
        ArtworkPlaceholderView(
            size: 36,
            cornerRadius: 8,
            clipShape: .rounded,
            iconSize: 14,
            iconOpacity: 0,
            themeColor: themeColor ?? ThemeStore.shared.appForegroundPalette.primaryColor.opacity(0.10),
            templateSeed: templateSeed
        )
    }

    /// Large placeholder for Now Playing skins (variable size)
    static func nowPlaying(
        size: CGFloat,
        cornerRadius: CGFloat,
        isCircle: Bool = false,
        themeColor: Color? = nil,
        templateSeed: String? = nil
    ) -> ArtworkPlaceholderView {
        ArtworkPlaceholderView(
            size: size,
            cornerRadius: isCircle ? size / 2 : cornerRadius,
            clipShape: isCircle ? .circle : .continuous,
            iconSize: max(24, size * 0.25),
            iconOpacity: 0.35,
            themeColor: themeColor,
            templateSeed: templateSeed
        )
    }

    /// Header placeholder for playlist/artist/album detail (220x220)
    static func header(
        size: CGFloat = 220,
        isCircle: Bool = false,
        themeColor: Color? = nil,
        templateSeed: String? = nil
    ) -> ArtworkPlaceholderView {
        ArtworkPlaceholderView(
            size: size,
            cornerRadius: isCircle ? size / 2 : 14,
            clipShape: isCircle ? .circle : .continuous,
            iconSize: max(44, size * 0.2),
            iconOpacity: 0.6,
            themeColor: themeColor,
            templateSeed: templateSeed
        )
    }

    /// Fullscreen mini player placeholder (44x44 at scale 1.0)
    static func fullscreenMiniPlayer(
        artworkSize: CGFloat,
        scale: CGFloat = 1.0,
        themeColor: Color? = nil,
        templateSeed: String? = nil
    ) -> ArtworkPlaceholderView {
        let scaledSize = artworkSize * scale
        return ArtworkPlaceholderView(
            size: scaledSize,
            cornerRadius: 12 * scale,
            clipShape: .continuous,
            iconSize: 22 * scale,
            iconOpacity: 0.6,
            themeColor: themeColor,
            templateSeed: templateSeed
        )
    }

    /// Queue row placeholder (44x44 at scale 1.0)
    static func queueRow(
        artworkSize: CGFloat,
        scale: CGFloat = 1.0,
        themeColor: Color? = nil,
        templateSeed: String? = nil
    ) -> ArtworkPlaceholderView {
        let scaledSize = artworkSize * scale
        return ArtworkPlaceholderView(
            size: scaledSize,
            cornerRadius: 6 * scale,
            clipShape: .continuous,
            iconSize: 16 * scale,
            iconOpacity: 0.4,
            themeColor: themeColor,
            templateSeed: templateSeed
        )
    }
}

// MARK: - Deterministic Template Cover Art

private struct FallbackCoverTemplateArtView: View {
    let template: FallbackCoverTemplate
    let size: CGFloat

    private var palette: FallbackCoverTemplate.Palette {
        template.palette
    }

    private func color(_ rgb: FallbackCoverTemplate.RGB, opacity: Double = 1.0) -> Color {
        Color(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: opacity)
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [color(palette.backgroundStart), color(palette.backgroundEnd)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            motif
        }
        .frame(width: size, height: size)
        .clipped()
    }

    @ViewBuilder
    private var motif: some View {
        switch template {
        case .resonanceRipples:
            ZStack {
                Circle()
                    .fill(color(palette.primaryAccent, opacity: 0.44))
                    .frame(width: size * 0.70, height: size * 0.70)
                    .offset(x: -size * 0.08, y: -size * 0.06)

                Circle()
                    .fill(color(palette.secondaryAccent, opacity: 0.46))
                    .frame(width: size * 0.56, height: size * 0.56)
                    .offset(x: size * 0.11, y: size * 0.09)

                Circle()
                    .fill(color(palette.highlight, opacity: 0.88))
                    .frame(width: size * 0.22, height: size * 0.22)
                    .offset(x: size * 0.01, y: size * 0.02)
            }

        case .vinylEclipse:
            ZStack {
                HollowCircleShape(innerRatio: 0.44)
                    .fill(
                        LinearGradient(
                            colors: [
                                color(palette.primaryAccent, opacity: 0.82),
                                color(palette.primaryAccent, opacity: 0.48)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        style: FillStyle(eoFill: true)
                    )
                    .frame(width: size * 0.74, height: size * 0.74)
                    .offset(x: -size * 0.04, y: size * 0.03)

                Circle()
                    .fill(color(palette.secondaryAccent, opacity: 0.92))
                    .frame(width: size * 0.32, height: size * 0.32)
                    .offset(x: -size * 0.04, y: size * 0.03)

                Circle()
                    .fill(color(palette.highlight, opacity: 0.65))
                    .frame(width: size * 0.10, height: size * 0.10)
                    .offset(x: -size * 0.04, y: size * 0.03)

                Circle()
                    .fill(color(palette.primaryAccent, opacity: 0.92))
                    .frame(width: size * 0.15, height: size * 0.15)
                    .offset(x: size * 0.29, y: -size * 0.27)
            }

        case .harmonicBars:
            ZStack {
                Circle()
                    .fill(color(palette.secondaryAccent, opacity: 0.24))
                    .frame(width: size * 0.82, height: size * 0.82)
                    .offset(x: size * 0.20, y: -size * 0.22)

                HStack(alignment: .center, spacing: size * 0.065) {
                    Capsule()
                        .fill(color(palette.secondaryAccent, opacity: 0.82))
                        .frame(width: size * 0.105, height: size * 0.30)
                    Capsule()
                        .fill(color(palette.highlight, opacity: 0.94))
                        .frame(width: size * 0.105, height: size * 0.56)
                    Capsule()
                        .fill(color(palette.primaryAccent, opacity: 0.88))
                        .frame(width: size * 0.105, height: size * 0.42)
                    Capsule()
                        .fill(color(palette.secondaryAccent, opacity: 0.78))
                        .frame(width: size * 0.105, height: size * 0.24)
                }
            }

        case .horizonMoon:
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                color(palette.primaryAccent, opacity: 0.95),
                                color(palette.primaryAccent, opacity: 0.62)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: size * 0.36, height: size * 0.36)
                    .offset(x: size * 0.14, y: -size * 0.15)

                HorizonWaveShape(crestRatio: 0.52, dipRatio: 0.68)
                    .fill(color(palette.secondaryAccent, opacity: 0.44))

                HorizonWaveShape(crestRatio: 0.64, dipRatio: 0.78)
                    .fill(color(palette.highlight, opacity: 0.30))
            }

        case .prismOrbit:
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.18, style: .continuous)
                    .fill(color(palette.secondaryAccent, opacity: 0.44))
                    .frame(width: size * 1.10, height: size * 0.26)
                    .rotationEffect(.degrees(-28))
                    .offset(y: size * 0.06)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                color(palette.highlight, opacity: 0.92),
                                color(palette.primaryAccent, opacity: 0.66)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: size * 0.46, height: size * 0.46)
                    .offset(x: -size * 0.08, y: -size * 0.04)

                Circle()
                    .fill(color(palette.highlight, opacity: 0.92))
                    .frame(width: size * 0.15, height: size * 0.15)
                    .offset(x: size * 0.24, y: -size * 0.23)
            }

        case .bauhausDisc:
            ZStack {
                LeftHalfDiscShape()
                    .fill(color(palette.primaryAccent, opacity: 0.82))
                    .frame(width: size * 0.62, height: size * 0.62)
                    .offset(x: -size * 0.04)

                HollowCircleShape(innerRatio: 0.54)
                    .fill(color(palette.secondaryAccent, opacity: 0.80), style: FillStyle(eoFill: true))
                    .frame(width: size * 0.52, height: size * 0.52)
                    .offset(x: size * 0.14, y: size * 0.06)

                Circle()
                    .fill(color(palette.highlight, opacity: 0.94))
                    .frame(width: size * 0.14, height: size * 0.14)
                    .offset(x: size * 0.14, y: size * 0.06)
            }
        }
    }
}

private struct HollowCircleShape: Shape {
    let innerRatio: CGFloat

    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addEllipse(in: rect)
        let inset = min(rect.width, rect.height) * ((1 - innerRatio) / 2)
        path.addEllipse(in: rect.insetBy(dx: inset, dy: inset))
        return path
    }
}

private struct LeftHalfDiscShape: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        path.addArc(
            center: center,
            radius: radius,
            startAngle: .degrees(90),
            endAngle: .degrees(270),
            clockwise: false
        )
        path.closeSubpath()
        return path
    }
}

private struct HorizonWaveShape: Shape {
    let crestRatio: CGFloat
    let dipRatio: CGFloat

    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        let startY = rect.height * crestRatio
        let endY = rect.height * (crestRatio + 0.08)
        path.move(to: CGPoint(x: 0, y: startY))
        path.addCurve(
            to: CGPoint(x: rect.width, y: endY),
            control1: CGPoint(x: rect.width * 0.34, y: rect.height * (crestRatio - 0.14)),
            control2: CGPoint(x: rect.width * 0.68, y: rect.height * dipRatio)
        )
        path.addLine(to: CGPoint(x: rect.width, y: rect.height))
        path.addLine(to: CGPoint(x: 0, y: rect.height))
        path.closeSubpath()
        return path
    }
}

// MARK: - Clip Shape Enum

enum ArtworkPlaceholderClipShape {
    case rounded        // Standard rounded rectangle
    case continuous     // Continuous corner style (iOS/macOS modern)
    case circle         // Circular clip
}

// MARK: - Preview

#Preview("Artwork Placeholder Variants") {
    VStack(spacing: 20) {
        HStack(spacing: 14) {
            ForEach(FallbackCoverTemplate.allCases, id: \.self) { template in
                ArtworkPlaceholderView.trackRow(templateSeed: "preview-\(template.rawValue)")
            }
        }

        HStack(spacing: 20) {
            ArtworkPlaceholderView.trackRow()

            ArtworkPlaceholderView.miniPlayer(templateSeed: "mini-player-preview")

            ArtworkPlaceholderView.trackRow(isGrayscale: true, templateSeed: "missing-track")
        }

        HStack(spacing: 20) {
            ArtworkPlaceholderView.nowPlaying(size: 180, cornerRadius: 12, templateSeed: "now-playing-1")

            ArtworkPlaceholderView.nowPlaying(size: 180, cornerRadius: 90, isCircle: true, templateSeed: "now-playing-2")
        }

        HStack(spacing: 20) {
            ArtworkPlaceholderView.header(size: 120, isCircle: false, templateSeed: "album-preview")

            ArtworkPlaceholderView.header(size: 120, isCircle: true)
        }
    }
    .padding()
    .environmentObject(ThemeStore.shared)
}
