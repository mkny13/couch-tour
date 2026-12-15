import AppKit
import CouchTourKit
import SwiftUI
import WebKit

/// Visible 16:9 YouTube IFrame Player API surface (#1108, D256).
/// Hosted in `PlayerRailView` when collapsed and in `ExpandedNowPlayingView` when expanded,
/// never in both simultaneously so two `WKWebView` instances cannot play concurrently.
struct YouTubePlayerView: View {
    @EnvironmentObject private var player: Player
    @Environment(\.ledgerColors) private var colors

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black

            if let session = player.youtubeSession {
                YouTubeWebView(
                    session: session,
                    startIndex: player.currentIndex ?? session.startIndex,
                    startSeconds: Double(player.positionMs) / 1000.0,
                    player: player
                )
            }

            if let error = player.youtubeError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text(error)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.82))
                .accessibilityIdentifier(AXIdentifiers.youtubePlayerError)
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(colors.panelBorder, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AXIdentifiers.youtubePlayer)
    }
}

private struct YouTubeWebView: NSViewRepresentable {
    let session: YouTubePlaybackSession
    let startIndex: Int
    let startSeconds: Double
    @ObservedObject var player: Player

    func makeCoordinator() -> Coordinator {
        Coordinator(player: player)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(context.coordinator, name: YouTubeEmbed.scriptMessageName)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.loadedSessionID = session.id
        player.attachYouTubeWebView(webView)
        loadSession(into: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.player = player
        guard context.coordinator.loadedSessionID != session.id else { return }
        context.coordinator.loadedSessionID = session.id
        player.attachYouTubeWebView(webView)
        loadSession(into: webView)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.evaluateJavaScript("window.couchTourPause && window.couchTourPause()", completionHandler: nil)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: YouTubeEmbed.scriptMessageName)
        let detachedPlayer = coordinator.player
        Task { @MainActor in
            detachedPlayer?.detachYouTubeWebView(webView)
        }
    }

    private func loadSession(into webView: WKWebView) {
        let html = YouTubeEmbed.embedHTML(
            for: session.ref,
            startIndex: startIndex,
            startSeconds: startSeconds,
            autoplay: player.isPlaying
        )
        webView.loadHTMLString(html, baseURL: URL(string: "https://www.youtube.com"))
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        weak var player: Player?
        var loadedSessionID: UUID?

        init(player: Player) {
            self.player = player
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == YouTubeEmbed.scriptMessageName,
                  let body = message.body as? [String: Any],
                  let event = YouTubeEmbed.parseEvent(body) else { return }
            Task { @MainActor [weak player] in
                player?.handleYouTubeEvent(event)
            }
        }
    }
}
