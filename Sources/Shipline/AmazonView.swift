import ShiplineCore
import SwiftUI
import WebKit

struct AmazonView: View {
    @State private var capturer = AmazonCapturer()

    var body: some View {
        AmazonWebView(webView: capturer.webView)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle("Amazon")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) { status }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu("More", systemImage: "ellipsis.circle") {
                        Button("Capture pages", systemImage: "doc.viewfinder") { Task { await capturer.capture() } }
                            .disabled(capturer.isCapturing)
                    }
                }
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

    private func banner(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(.regularMaterial)
    }
}

struct AmazonWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
