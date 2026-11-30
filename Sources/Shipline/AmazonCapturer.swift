import Observation
import ShiplineCore
import ShiplineKit
import WebKit

@Observable
final class AmazonCapturer {
    enum State {
        case idle
        case capturing(page: Int, of: Int)
        case finished(uploaded: Int, errors: [String])
        case failed(String)
    }

    enum CaptureError: Error {
        case signedOut
        case unreadable(String)
    }

    private(set) var state: State = .idle
    let webView: WKWebView
    private let navigation = NavigationWaiter()
    private let service: ShipmentService

    init(service: ShipmentService = ShipmentService()) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = navigation
        webView.allowsBackForwardNavigationGestures = true
        self.service = service
        webView.load(URLRequest(url: AmazonPage.orderHistory.url))
    }

    var isCapturing: Bool {
        if case .capturing = state { true } else { false }
    }

    func capture() async {
        guard !isCapturing else { return }
        state = .capturing(page: 1, of: 1)
        var pages: [(AmazonPage, String)] = []
        var errors: [String] = []
        do {
            let history = try await load(AmazonPage.orderHistory)
            pages.append((AmazonPage.orderHistory, history))
            let links = try await webView.evaluateJavaScript("Array.from(document.querySelectorAll('a[href]')).map(a => a.href)") as? [String] ?? []
            let followUps = AmazonPage.followUps(fromLinks: links)
            for (index, page) in followUps.enumerated() {
                state = .capturing(page: index + 2, of: followUps.count + 1)
                do {
                    pages.append((page, try await load(page)))
                } catch {
                    errors.append("\(page.kind.rawValue): \(describe(error))")
                }
            }
        } catch {
            state = .failed(describe(error))
            webView.load(URLRequest(url: AmazonPage.orderHistory.url))
            return
        }
        let identifiers = pages.reduce(into: Set<String>()) { $0.formUnion(AmazonScrubber.identifiers(in: $1.1)) }
        var uploaded = 0
        for (page, html) in pages {
            do {
                try await service.uploadCapture(page, html: AmazonScrubber.scrub(html, identifiers: identifiers))
                uploaded += 1
            } catch {
                errors.append("upload \(page.kind.rawValue): \(error.message)")
            }
        }
        state = .finished(uploaded: uploaded, errors: errors)
        webView.load(URLRequest(url: AmazonPage.orderHistory.url))
    }

    private func load(_ page: AmazonPage) async throws -> String {
        try await navigation.wait { webView.load(URLRequest(url: page.url)) }
        try await Task.sleep(for: .seconds(2))
        if let url = webView.url, AmazonPage.isSignIn(url) { throw CaptureError.signedOut }
        guard let html = try await webView.evaluateJavaScript("document.documentElement.outerHTML") as? String else {
            throw CaptureError.unreadable(page.url.absoluteString)
        }
        return html
    }

    private func describe(_ error: Error) -> String {
        switch error {
        case CaptureError.signedOut: "Sign in to Amazon first."
        case CaptureError.unreadable(let url): "Couldn't read \(url)."
        default: error.localizedDescription
        }
    }
}

final class NavigationWaiter: NSObject, WKNavigationDelegate {
    private var pending: CheckedContinuation<Void, Error>?

    func wait(starting start: () -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            pending?.resume(throwing: CancellationError())
            pending = continuation
            start()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pending?.resume()
        pending = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(error)
    }

    private func finish(_ error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        pending?.resume(throwing: error)
        pending = nil
    }
}
