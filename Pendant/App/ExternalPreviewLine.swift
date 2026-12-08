import SwiftUI

/// An external app's preview under the swollen small capsule, drawn like the song line: grey semibold text, each item with its
/// symbol (or picture) in front. Centred by default; `leading` / `trailing` push the row to one side, `spread` puts the items
/// at both ends (and in between) without separators.
struct ExternalPreviewLine: View {
    let appID: String
    let preview: ExternalPreview

    var body: some View {
        Group {
            if preview.alignment == "spread" {
                HStack(spacing: 14) {
                    ForEach(preview.items.indices, id: \.self) { index in
                        if index > 0 { Spacer(minLength: 0) }
                        item(preview.items[index])
                    }
                }
            } else {
                HStack(spacing: 6) {
                    ForEach(preview.items.indices, id: \.self) { index in
                        if index > 0, !preview.separatorText.trimmingCharacters(in: .whitespaces).isEmpty {
                            Text(verbatim: preview.separatorText).foregroundStyle(.white.opacity(0.35))
                        }
                        item(preview.items[index])
                    }
                }
                .frame(maxWidth: .infinity, alignment: frameAlignment)
            }
        }
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(.white.opacity(0.58))
        .lineLimit(1)
    }

    private var frameAlignment: Alignment {
        switch preview.alignment {
        case "leading": .leading
        case "trailing": .trailing
        default: .center
        }
    }

    @ViewBuilder private func item(_ item: ExternalPreview.Item) -> some View {
        HStack(spacing: 5) {
            if let name = item.image, let image = ExternalContentStore.shared.image(appID, name) {
                Image(decorative: image.frames[0], scale: 2)
                    .resizable().scaledToFit()
                    .frame(width: 13, height: 13)
            } else if let symbol = item.symbol {
                Image(systemName: symbol).foregroundStyle(tint(item) ?? .white.opacity(0.58))
            }
            Text(verbatim: item.text).truncationMode(.tail)
        }
    }

    private func tint(_ item: ExternalPreview.Item) -> Color? {
        guard let hex = item.tint, let rgb = ExternalSlotContent.rgb(hex) else { return nil }
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}
