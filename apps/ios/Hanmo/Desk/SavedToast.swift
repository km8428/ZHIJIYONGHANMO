import SwiftUI

/// Says that what was shared is in the photo library now, over whatever page is up. A tap opens
/// Photos: the system has no way to open it at one picture, but the newest is what it shows last.
@MainActor
enum SavedToast {
    /// Refused is nearly always that the app may not add to the library: a tap opens where that is set.
    enum Outcome {
        case saved, refused

        fileprivate var words: LocalizedStringResource { self == .saved ? "已保存到相册" : "没能保存到相册" }
        fileprivate var way: LocalizedStringKey { self == .saved ? "去查看" : "去设置" }
        fileprivate var address: String { self == .saved ? "photos-redirect://" : UIApplication.openSettingsURLString }
    }

    private static weak var shown: UIView?
    private static let stays = 4.0

    static func show(_ outcome: Outcome, in window: UIWindow) {
        shown?.removeFromSuperview()
        let host = UIHostingController(rootView: Face(outcome: outcome) {
            if let place = URL(string: outcome.address) { UIApplication.shared.open(place) }
            hide(shown)
        })
        host.safeAreaRegions = []
        host.sizingOptions = .intrinsicContentSize
        guard let view = host.view else { return }
        view.backgroundColor = .clear
        view.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            // Under the page's own buttons; those are down the side where nothing is kept clear at
            // the top (the inside of an iPhone Duo held sideways).
            view.topAnchor.constraint(equalTo: window.safeAreaLayoutGuide.topAnchor,
                                      constant: window.safeAreaInsets.top > 20 ? 60 : 12),
            view.widthAnchor.constraint(lessThanOrEqualTo: window.widthAnchor, constant: -32),
        ])
        shown = view

        UINotificationFeedbackGenerator().notificationOccurred(outcome == .saved ? .success : .error)
        UIAccessibility.post(notification: .announcement, argument: String(localized: outcome.words))
        view.alpha = 0
        view.transform = CGAffineTransform(translationX: 0, y: -14)
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0) {
            view.alpha = 1
            view.transform = .identity
        }
        Task { [weak view] in
            try? await Task.sleep(for: .seconds(stays))
            hide(view)
        }
    }

    private static func hide(_ view: UIView?) {
        guard let view else { return }
        UIView.animate(withDuration: 0.25) {
            view.alpha = 0
            view.transform = CGAffineTransform(translationX: 0, y: -14)
        } completion: { _ in view.removeFromSuperview() }
    }

    private struct Face: View {
        let outcome: Outcome
        let open: () -> Void

        var body: some View {
            Button(action: open) {
                HStack(spacing: 14) {
                    Text(outcome.words)
                    HStack(spacing: 4) {
                        Text(outcome.way)
                        Image(systemName: "chevron.forward").font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                }
                .font(.system(size: 15, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 20)
                .frame(height: 46)
                .background(.regularMaterial, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        }
    }
}
