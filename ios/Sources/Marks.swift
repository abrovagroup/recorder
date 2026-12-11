import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

extension Mark {
    /// Barevné kroužky mají barvu, ikonky jsou v barvě textu.
    var color: Color? {
        switch self {
        case .red: return Color(red: 1.0, green: 0.271, blue: 0.227)      // #FF453A
        case .yellow: return Color(red: 1.0, green: 0.839, blue: 0.039)   // #FFD60A
        case .green: return Color(red: 0.188, green: 0.820, blue: 0.345)  // #30D158
        case .blue: return Color(red: 0.039, green: 0.518, blue: 1.0)     // #0A84FF
        case .purple: return Color(red: 0.749, green: 0.353, blue: 0.949) // #BF5AF2
        default: return nil
        }
    }

    /// SF Symbol; robot je vlastní obrázek („Robot“ v Assets).
    var symbol: String? {
        switch self {
        case .star: return "star.fill"
        case .dollar: return "dollarsign"
        case .idea: return "lightbulb.fill"
        case .computer: return "desktopcomputer"
        case .robot: return nil
        default: return "circle.fill"
        }
    }

    /// Obrázek do nabídek (kontextová nabídka, filtr). Nabídky barvu z SwiftUI nepřevezmou, proto UIImage.
    var menuImage: Image {
        #if canImport(UIKit)
        if let color, let image = UIImage(systemName: "circle.fill")?.withTintColor(UIColor(color), renderingMode: .alwaysOriginal) {
            return Image(uiImage: image)
        }
        #endif
        if let symbol { return Image(systemName: symbol) }
        return Image("Robot")
    }
}

/// Ikona značky v seznamu a v detailu.
struct MarkIcon: View {
    let mark: Mark
    var size: CGFloat = 14
    var tint: Color = Theme.text

    var body: some View {
        Group {
            if let color = mark.color {
                Circle().fill(color).frame(width: size * 0.78, height: size * 0.78)
            } else if let symbol = mark.symbol {
                Image(systemName: symbol)
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(tint)
            } else {
                Image("Robot")
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .frame(width: size * 1.2, height: size * 1.2)
                    .foregroundStyle(tint)
            }
        }
        .frame(width: size * 1.25, height: size * 1.25)
        .accessibilityLabel(mark.name)
    }
}

/// Značky nahrávky vedle sebe.
struct MarkRow: View {
    let marks: [Mark]
    var size: CGFloat = 12
    var tint: Color = Theme.secondary

    var body: some View {
        HStack(spacing: size * 0.3) {
            ForEach(marks) { MarkIcon(mark: $0, size: size, tint: tint) }
        }
    }
}

/// Deset značek ve dvou řadách; klepnutí značku přidá nebo odebere, výběr zůstane otevřený.
struct MarkPicker: View {
    let selected: [Mark]
    let toggle: (Mark) -> Void

    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow { ForEach(Mark.allCases.prefix(5)) { cell($0) } }
            GridRow { ForEach(Mark.allCases.suffix(5)) { cell($0) } }
        }
        .padding(12)
        .sensoryFeedback(.selection, trigger: selected)
    }

    private func cell(_ mark: Mark) -> some View {
        let on = selected.contains(mark)
        return Button { toggle(mark) } label: {
            MarkIcon(mark: mark, size: 19, tint: on ? Theme.text : Theme.secondary)
                .frame(width: 48, height: 48)
                .background(Circle().fill(on ? Color.white.opacity(0.14) : .clear))
                .overlay(Circle().strokeBorder(on ? Theme.text : .clear, lineWidth: 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mark.name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
