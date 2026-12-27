import SwiftUI

/// The app's appearance, chosen in Settings. Stored in UserDefaults under `storageKey`.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let storageKey = "appearance"

    var id: String { rawValue }

    /// nil follows the device's appearance, including switching with the system.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// PortQuarry startup screen.
/// `reveal` drives the boot-to-system transition. At 0 the boot screen is at rest;
/// at 1 the logo has grown and faded away to show the guest's first frame.
struct BootScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    var reveal: CGFloat = 0

    private let artworkWidth: CGFloat = 100.0 / 414.0
    private let verticalCenter: CGFloat = 0.5
    private let growth: CGFloat = 0.55

    var body: some View {
        GeometryReader { geometry in
            let dark = colorScheme == .dark
            ZStack {
                (dark ? Color.black : Color.white)
                Image("Logo")
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(width: geometry.size.width * artworkWidth)
                    .scaleEffect(1 + growth * reveal)
                    .position(x: geometry.size.width / 2, y: geometry.size.height * verticalCenter)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .opacity(1 - reveal)
            .clipped()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L("Starting")))
    }
}
