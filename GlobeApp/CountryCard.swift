import SwiftUI

/// Explore nation-label popup: liquid-glass card at the bottom with
/// a tappable flag + name row that re-centres on the country, and a
/// close button that clears the highlight (gizmo spec).
///
/// Disputed badge/note render only when the country is flagged
/// disputed; the current 10m dataset does not wire that up, so no
/// disputed label is invented. The dataset's own name is always
/// shown, never a relabelled one.
struct CountryCard: View {

    var country: Country
    var onClose: () -> Void
    var onRecentre: () -> Void

    var body: some View {
        LiquidGlassPanel(radius: 32) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    Button(action: onRecentre) {
                        HStack(spacing: 14) {
                            Text(country.flagEmoji)
                                .font(.system(size: 44))
                                .frame(width: 56)
                            Text(country.localizedName
                                 + (country.isDisputed ? " ꙳" : ""))
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.5),
                                        radius: 3, y: 1)
                                .lineLimit(1)
                                // Full name always fits (Andy
                                // 2026-12-09, South Georgia and
                                // the South Sandwich Islands):
                                // shrink only just enough, only
                                // when it would otherwise clip.
                                .minimumScaleFactor(0.4)
                                .multilineTextAlignment(.leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Re-centre on \(country.localizedName)")

                    Spacer()

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 32, height: 32)
                            .earthGlass(.circle, interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }

                if country.isDisputed {
                    Text("⚠️ Disputed territory")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.orange.opacity(0.85),
                                    in: Capsule())
                    if let note = country.disputeNote {
                        Text(note)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Color(red: 1.0,
                                                   green: 0xb0 / 255,
                                                   blue: 0x66 / 255))
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .frame(maxWidth: 340, alignment: .leading)
        }
    }
}
