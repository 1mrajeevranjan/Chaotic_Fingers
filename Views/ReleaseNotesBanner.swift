import SwiftUI
import Observation
import ChaoticFingersCore

/// The running version's release notes, read once from the update feed after
/// an update, until the user dismisses them.
@Observable
@MainActor
final class ReleaseNotesModel {
    static let handledKey = "releaseNotes.handledVersion"

    let version: String
    private(set) var notes: [String]?
    private var isLoading = false
    private var isRetryScheduled = false

    /// A failed load tries again this often, so notes still arrive when the
    /// first launch after an update had no network (e.g. at login, before
    /// Wi-Fi has joined).
    // ponytail: fixed interval, no backoff — one tiny request a minute while the feed is down.
    private static let retryDelay: TimeInterval = 60

    init(version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0") {
        self.version = version
    }

    /// Sparkle's feed. A `SUFeedURL` default (e.g. `-SUFeedURL` on the command
    /// line) wins, as it does for Sparkle itself, so both read the same feed.
    private var feedURL: URL? {
        let string = UserDefaults.standard.string(forKey: "SUFeedURL")
            ?? Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
        return string.flatMap(URL.init(string:))
    }

    /// Safe to call repeatedly — at launch, and each time the dashboard opens,
    /// so a feed that was unreachable earlier is tried again.
    func load() async {
        guard notes == nil, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let defaults = UserDefaults.standard
        let handled = defaults.string(forKey: Self.handledKey)
        guard ReleaseNotes.shouldShow(current: version, handled: handled) else {
            // Fresh install: nothing here is new to this user.
            if handled == nil { defaults.set(version, forKey: Self.handledKey) }
            return
        }
        guard let url = feedURL else { return }
        do {
            let (data, _) = try await URLSession.shared.data(for: URLRequest(
                url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10))
            // Unreachable feed or no notes yet: stay unhandled, try again later.
            guard let items = ReleaseNotes.items(inAppcast: String(decoding: data, as: UTF8.self), version: version),
                  !items.isEmpty else { return }
            notes = items
        } catch {
            NSLog("Release notes unavailable: \(error.localizedDescription)")
            // One retry at a time, however often the dashboard reopens meanwhile.
            guard !isRetryScheduled else { return }
            isRetryScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelay) { [weak self] in
                MainActor.assumeIsolated {
                    self?.isRetryScheduled = false
                    Task { await self?.load() }
                }
            }
        }
    }

    func dismiss() {
        UserDefaults.standard.set(version, forKey: Self.handledKey)
        notes = nil
    }
}

/// "What's new" card at the top of the dashboard.
struct ReleaseNotesBanner: View {
    @Environment(ReleaseNotesModel.self) private var model

    var body: some View {
        if let notes = model.notes {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.small) {
                HStack(spacing: AppTheme.Spacing.small) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    Text("What's new in \(model.version)")
                        .font(.callout.weight(.semibold))
                    Spacer(minLength: AppTheme.Spacing.small)
                    Button("Got it") { model.dismiss() }
                        .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: AppTheme.Spacing.tiny) {
                    ForEach(Array(notes.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.small) {
                            Text("•").foregroundStyle(.secondary).accessibilityHidden(true)
                            Text(line).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.caption)
                    }
                }
            }
            .padding(AppTheme.Spacing.medium)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.08))
            .boxedPane()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("What's new in \(model.version)")
        }
    }
}
