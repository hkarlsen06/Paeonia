import SafariServices
import SwiftUI

/// A page on paeonia.no that the app shows in its in-app browser. `Identifiable` so it
/// can drive a `.sheet(item:)` presentation directly.
enum LegalLink: String, Identifiable {
    case privacy
    case terms
    case support

    var id: String { rawValue }

    var url: URL {
        guard let url = URL(string: "https://paeonia.no/\(rawValue)") else {
            preconditionFailure("Invalid Paeonia legal URL path: \(rawValue)")
        }

        return url
    }
}

extension View {
    /// Shows `link` in the in-app browser, so reading the terms or support never leaves the app.
    func legalLinkSheet(_ link: Binding<LegalLink?>) -> some View {
        sheet(item: link) { link in
            SafariView(url: link.url)
                .ignoresSafeArea()
        }
    }
}

/// A thin SwiftUI wrapper around `SFSafariViewController`.
private struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.dismissButtonStyle = .close
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
