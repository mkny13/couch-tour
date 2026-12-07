import CouchTourKit
import SwiftUI

/// All phish.in tags grouped by category (#988). Reached via `Route.tagsIndex` from the Phish artist page.
struct TagsIndexView: View {
    @State private var tags: [TagInfo] = []
    @State private var loadState: LoadState = .loading

    private var groupedTags: [(group: String, items: [TagInfo])] {
        let grouped = Dictionary(grouping: tags) { tag in
            let g = tag.group?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (g?.isEmpty == false) ? g! : "Other"
        }
        return grouped.keys.sorted().map { key in
            (group: key, items: grouped[key] ?? [])
        }
    }

    var body: some View {
        Group {
            switch loadState {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                ErrorView(message: message) { await load() }
            case .loaded:
                List {
                    Section {
                        ForEach(groupedTags, id: \.group) { section in
                            Section(section.group) {
                                ForEach(section.items) { tag in
                                    NavigationLink(value: Route.tag(TagRef(slug: tag.slug, name: tag.name))) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(tag.name)
                                                .font(.headline)
                                                .accessibilityIdentifier("\(AXIdentifiers.tagsRow).\(tag.slug)")
                                            if let description = tag.description, !description.isEmpty {
                                                Text(description)
                                                    .font(.subheadline)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Text("\(tag.showsCount) \(plural(tag.showsCount, "show")) · \(tag.tracksCount) \(plural(tag.tracksCount, "track"))")
                                                .font(.caption)
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                }
                            }
                        }
                    } footer: {
                        Text("Tags from phish.in")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier(AXIdentifiers.tagsIndex)
        }
        .navigationTitle("Tags")
        .task { await load() }
    }

    private func load() async {
        loadState = .loading
        do {
            tags = try await TagCatalog.shared.tags()
            loadState = .loaded
        } catch {
            loadState = .failed("Couldn't load tags: \(error.localizedDescription)")
        }
    }
}
