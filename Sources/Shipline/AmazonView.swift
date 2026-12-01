import ShiplineCore
import SwiftUI
import WebKit

struct AmazonView: View {
    @State private var capturer = AmazonCapturer()
    @State private var syncer = AmazonSyncer.shared
    @State private var confirmingSignOut = false
    @State private var newPlace: Place?

    var body: some View {
        AmazonWebView(webView: capturer.webView)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("Amazon")
            .inlineNavigationTitle()
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    sync
                    status
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Sync now", systemImage: "arrow.triangle.2.circlepath") { Task { await syncer.sync() } }
                        .disabled(syncer.isSyncing)
                }
                ToolbarItem(placement: .secondaryAction) {
                    Menu("More", systemImage: "ellipsis.circle") {
                        Button("Capture pages", systemImage: "doc.viewfinder") { Task { await capturer.capture() } }
                            .disabled(capturer.isCapturing)
                        Button("Sign out of Amazon", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { confirmingSignOut = true }
                    }
                }
            }
            .confirmationDialog("Sign out of Amazon?", isPresented: $confirmingSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) {
                    Task {
                        await syncer.signOut()
                        capturer.webView.load(URLRequest(url: AmazonPage.orderHistory.url))
                    }
                }
            } message: {
                Text("Shipline stops syncing Amazon orders until you sign in again.")
            }
            .sheet(item: $newPlace) { place in
                PlaceEditor(place: place) { PlacesModel.shared.upsert($0) }
            }
    }

    @ViewBuilder private var sync: some View {
        if case .syncing(let page, let total) = syncer.state {
            banner { ProgressView("Syncing Amazon page \(page) of \(total)…") }
        } else if let outcome = syncer.outcome {
            banner {
                VStack(alignment: .leading, spacing: 4) {
                    if let failure = outcome.failure {
                        Label(failure, systemImage: "xmark.octagon").foregroundStyle(.red)
                    } else {
                        Label("Synced \(outcome.at.formatted(.relative(presentation: .named)))", systemImage: "checkmark.circle").font(.headline)
                    }
                    ForEach(outcome.lines, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    ForEach(outcome.unmatched, id: \.self) { shipTo in
                        HStack {
                            Label("Unmatched ship-to: \(shipTo.cityState ?? "unknown city")", systemImage: "mappin.slash")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                            Spacer()
                            Button("Add as place") { newPlace = Place(name: "", address: PostalAddress(lines: Self.withoutRecipient(shipTo.lines))) }
                                .font(.caption)
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
        } else if let lastSynced = syncer.lastSynced {
            banner { Label("Last synced \(lastSynced.formatted(.relative(presentation: .named)))", systemImage: "clock") }
        } else {
            banner { Label("Sign in below, then tap Sync now.", systemImage: "person.crop.circle.badge.questionmark") }
        }
    }

    @ViewBuilder private var status: some View {
        switch capturer.state {
        case .idle:
            EmptyView()
        case .capturing(let page, let total):
            banner { ProgressView("Capturing page \(page) of \(total)…") }
        case .finished(let uploaded, let errors):
            banner {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Uploaded \(uploaded) page\(uploaded == 1 ? "" : "s")", systemImage: errors.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(.headline)
                    ForEach(errors, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                }
            }
        case .failed(let message):
            banner { Label(message, systemImage: "xmark.octagon").foregroundStyle(.red) }
        }
    }

    private static func withoutRecipient(_ lines: [String]) -> [String] {
        guard let street = lines.firstIndex(where: { $0.first?.isNumber == true }) else { return lines }
        return Array(lines[street...]).filter { !["united states", "usa", "us"].contains($0.lowercased()) }
    }

    private func banner(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(.regularMaterial)
    }
}

#if os(macOS)
struct AmazonWebView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#else
struct AmazonWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#endif
