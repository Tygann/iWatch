import SwiftUI

private struct ReferencePosterReporter: EnvironmentKey {
    static let defaultValue: (@MainActor (String?, CGRect) -> Void)? = nil
}

private struct ReferencePosterHiddenPath: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct ReferencePosterTarget: ViewModifier {
    let path: String?
    @Environment(\.referencePosterReporter) private var report
    @Environment(\.referencePosterHiddenPath) private var hiddenPath

    func body(content: Content) -> some View {
        content
            .opacity(hiddenPath != nil && hiddenPath == path ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { report?(path, $0) }
            .onDisappear { report?(path, .zero) }
    }
}

private extension EnvironmentValues {
    var referencePosterHiddenPath: String? {
        get { self[ReferencePosterHiddenPath.self] }
        set { self[ReferencePosterHiddenPath.self] = newValue }
    }
    var referencePosterReporter: (@MainActor (String?, CGRect) -> Void)? {
        get { self[ReferencePosterReporter.self] }
        set { self[ReferencePosterReporter.self] = newValue }
    }
}

extension View {
    func referencePosterTarget(path: String?) -> some View {
        modifier(ReferencePosterTarget(path: path))
    }
}

/// Explicit experimental presentation; other modes never enter this overlay.
struct ReferencePosterPresentation: View {
    let ref: MediaRef
    let flight: MoviePosterFlight
    let selection: MovieCatalogSelection?
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var target: CGRect = .zero
    @State private var moving: CGRect?
    @State private var visible = false
    @State private var closing = false

    var body: some View {
        GeometryReader { geometry in
            let viewport = geometry.frame(in: .global)
            ZStack(alignment: .topLeading) {
                NavigationStack {
                    MediaDetailView(ref: ref, fadesInFromPoster: false, movieCatalogSelection: selection)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { close(in: viewport) }
                                    .accessibilityIdentifier("reference-poster-close")
                            }
                        }
                }
                .background(.background)
                .environment(\.referencePosterReporter) { path, frame in
                    guard path == flight.path else { return }
                    target = frame
                }
                .environment(\.referencePosterHiddenPath, moving == nil ? nil : flight.path)
                .opacity(visible ? 1 : 0)
                .allowsHitTesting(visible && !closing)

                if let moving {
                    Image(uiImage: flight.artwork)
                        .resizable()
                        .scaledToFill()
                        .frame(width: moving.width, height: moving.height)
                        .clipShape(.rect(cornerRadius: flight.sourceCornerRadius))
                        .position(x: moving.midX - viewport.minX, y: moving.midY - viewport.minY)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityAction(.escape) { close(in: viewport) }
            .task {
                for _ in 0..<12 where target.isEmpty {
                    do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                }
                guard !closing else { return }
                if !reduceMotion, viewport.contains(target), let source = flight.liveSource?(), viewport.contains(source) {
                    moving = source
                    do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
                    guard !closing else { return }
                    withAnimation(.easeInOut(duration: 0.32), completionCriteria: .removed) {
                        moving = target
                        visible = true
                    } completion: {
                        if !closing { moving = nil }
                    }
                } else {
                    visible = true
                }
            }
        }
    }

    private func close(in viewport: CGRect) {
        guard !closing else { return }
        closing = true
        guard !reduceMotion, viewport.contains(target), let source = flight.liveSource?(),
              viewport.contains(source), moving == nil else {
            dismiss()
            return
        }
        moving = target
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(24))
            withAnimation(.easeInOut(duration: 0.32), completionCriteria: .removed) {
                moving = source
                visible = false
            } completion: {
                dismiss()
            }
        }
    }
}
