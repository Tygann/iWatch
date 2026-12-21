import SwiftUI
import WebKit

struct YouTubeTrailerPlayback: Identifiable {
    let id: String
    let title: String
    let embedRequest: URLRequest
    let watchURL: URL

    init?(video: MediaSupplementaryDetails.Video, bundleID: String? = Bundle.main.bundleIdentifier) {
        guard let watchURL = video.destinationURL,
              let bundleID, let origin = URL(string: "https://\(bundleID.lowercased())") else { return nil }

        var embed = URLComponents()
        embed.scheme = "https"
        embed.host = "www.youtube.com"
        embed.path = "/embed/\(video.key)"
        embed.queryItems = [
            .init(name: "autoplay", value: "1"),
            .init(name: "playsinline", value: "1"),
            .init(name: "origin", value: origin.absoluteString)
        ]
        guard let embedURL = embed.url else { return nil }
        var request = URLRequest(url: embedURL)
        // YouTube requires the app's registered bundle identifier as the WebView referrer.
        request.setValue(origin.absoluteString, forHTTPHeaderField: "Referer")
        id = video.key
        title = video.name
        embedRequest = request
        self.watchURL = watchURL
    }
}

extension MediaSupplementaryDetails {
    var playableTrailers: [YouTubeTrailerPlayback] {
        guard let trailer else { return [] }
        return ([trailer] + moreTrailers).compactMap { YouTubeTrailerPlayback(video: $0) }
    }
}

struct TrailerListSelection: Identifiable {
    let id = UUID()
    let trailers: [YouTubeTrailerPlayback]
}

struct TrailerListView: View {
    let trailers: [YouTubeTrailerPlayback]
    @Environment(\.dismiss) private var dismiss
    @State private var playing: YouTubeTrailerPlayback?

    var body: some View {
        NavigationStack {
            List(trailers) { trailer in
                Button {
                    playing = trailer
                } label: {
                    Label(trailer.id == trailers.first?.id ? "Main Trailer" :
                            (trailer.title.isEmpty ? "Trailer" : trailer.title), systemImage: "play.circle")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .navigationTitle("Trailers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .fullScreenCover(item: $playing) { trailer in
            YouTubeTrailerPlayer(trailer: trailer)
        }
    }
}

struct YouTubeTrailerPlayer: View {
    let trailer: YouTubeTrailerPlayback
    @Environment(\.dismiss) private var dismiss
    @State private var loadFailed = false

    init(trailer: YouTubeTrailerPlayback) {
        self.trailer = trailer
    }


    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ZStack {
                    Color.black.ignoresSafeArea()
                    if loadFailed {
                        ContentUnavailableView {
                            Label("Trailer Unavailable", systemImage: "play.rectangle")
                        } description: {
                            Text("This trailer couldn’t load in iWatch.")
                        } actions: {
                            Link("Watch on YouTube", destination: trailer.watchURL)
                                .buttonStyle(.bordered)
                                .accessibilityIdentifier("trailer-player-fallback")
                        }
                    } else {
                        YouTubeTrailerWebView(request: trailer.embedRequest) { loadFailed = true }
                            .frame(height: min(geometry.size.height, max(200, geometry.size.width * 9 / 16)))
                    }
                }
            }
            .navigationTitle(trailer.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(role: .close) { dismiss() }
                        .accessibilityIdentifier("trailer-player-close")
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct YouTubeTrailerWebView: UIViewRepresentable {
    let request: URLRequest
    let onFailure: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFailure: onFailure) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        // Opening this view is already the user's explicit Play action.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        view.accessibilityIdentifier = "trailer-player-web-view"
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("UITEST_MODE") { return view }
        #endif
        view.load(request)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.navigationDelegate = nil
        uiView.stopLoading()
        uiView.loadHTMLString("", baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onFailure: () -> Void
        init(onFailure: @escaping () -> Void) { self.onFailure = onFailure }
        func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            if navigationResponse.isForMainFrame,
               let response = navigationResponse.response as? HTTPURLResponse,
               response.statusCode >= 400 {
                onFailure()
                return .cancel
            }
            return .allow
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            onFailure()
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { onFailure() }
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as NSError).code != NSURLErrorCancelled { onFailure() }
        }
    }
}
