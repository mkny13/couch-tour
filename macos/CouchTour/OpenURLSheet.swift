import CouchTourKit
import SwiftUI

/// What a route's crumb reads before the fetch finds the real title.
func externalSourcePlaceholderTitle(_ ref: ExternalSourceRef) -> String {
    switch ref {
    case .archive(let id): return id
    case .m3u(let url): return URLComponents(string: url)?.host ?? "Playlist"
    case .youtube(let yt):
        switch yt {
        case .video(let id): return id
        case .playlist(let id, _): return id
        case .channel(let locator):
            switch locator {
            case .channelId(let id): return id
            case .handle(let handle): return "@\(handle)"
            case .custom(let name): return name
            case .user(let username): return username
            }
        }
    }
}

/// Paste an archive.org item or `.m3u` URL (#882). Validates with `parseExternalSourceUrl`
/// and shows the reason inline rather than navigating anywhere on a bad paste.
struct OpenURLSheet: View {
    let onOpen: (ExternalSourceRef) -> Void
    let onCancel: () -> Void

    @State private var text = ""
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Open URL").font(.headline)
            Text("Paste a YouTube video/playlist/channel link, archive.org item link, or an https:// .m3u playlist.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("https://www.youtube.com/@phish or https://archive.org/details/…", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(submit)
                .accessibilityIdentifier(AXIdentifiers.openURLField)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button("Open", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .frame(width: 440)
        .onAppear { focused = true }
        .onChange(of: text) { _, _ in error = nil }
    }

    private func submit() {
        guard let ref = parseExternalSourceUrl(text) else {
            error = "That isn't a YouTube video/playlist/channel URL, an archive.org item link (https://archive.org/details/…), or an https:// .m3u URL."
            return
        }
        onOpen(ref)
    }
}
