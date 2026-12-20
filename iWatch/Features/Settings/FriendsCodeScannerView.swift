import AVFoundation
import SwiftUI
import UIKit
import Vision
import VisionKit

nonisolated enum FriendsScannerAvailability: Equatable {
    case ready, requestPermission, denied, unavailable

    init(authorization: AVAuthorizationStatus, supported: Bool, available: Bool) {
        if !supported {
            self = .unavailable
            return
        }
        switch authorization {
        case .notDetermined: self = .requestPermission
        case .denied, .restricted: self = .denied
        case .authorized: self = available ? .ready : .unavailable
        @unknown default: self = .unavailable
        }
    }
}

struct FriendsCodeScannerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var pasted = ""
    @State private var scanning = false
    @State private var cameraIssue: FriendsScannerAvailability?
    @State private var invalidLink = false
    @State private var isCheckingPermission = false
    let onScan: (String) -> Bool

    var body: some View {
        NavigationStack {
            List {
                if scanning {
                    FriendsLiveQRScanner(onScan: accept, onUnavailable: {
                        scanning = false
                        cameraIssue = .unavailable
                    })
                    .frame(height: 230)
                    .accessibilityLabel("Point the camera at an iWatch card")
                    .listRowInsets(EdgeInsets())
                } else {
                    Section {
                        Button {
                            Task { await startCamera() }
                        } label: {
                            Label("Use Camera", systemImage: "qrcode.viewfinder")
                        }
                        .disabled(isCheckingPermission)
                        if cameraIssue == .denied {
                            Button("Open Settings") {
                                if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                                    openURL(settingsURL)
                                }
                            }
                        }
                    } footer: {
                        if cameraIssue == .denied {
                            Text("Camera access is off. Enable it in Settings or paste a link below.")
                        } else if cameraIssue == .unavailable {
                            Text("Scanning is unavailable on this device. Paste a link below or use the Camera app on another device.")
                        }
                    }
                }

                Section {
                    TextField("Paste iWatch link", text: $pasted)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Open Link") { _ = accept(pasted) }
                        .disabled(pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("Use a Link Instead")
                } footer: {
                    if invalidLink {
                        Text("This isn’t a recognized iWatch card or invite link.")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("You can also scan an iWatch QR code with the iPhone Camera app.")
                    }
                }
            }
            .navigationTitle("Scan iWatch Card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onDisappear { scanning = false }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { scanning = false }
            }
        }
    }

    private func accept(_ payload: String) -> Bool {
        guard onScan(payload.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            invalidLink = true
            return false
        }
        dismiss()
        return true
    }

    private var availability: FriendsScannerAvailability {
        .init(authorization: AVCaptureDevice.authorizationStatus(for: .video),
              supported: DataScannerViewController.isSupported, available: DataScannerViewController.isAvailable)
    }

    private func startCamera() async {
        guard !isCheckingPermission else { return }
        isCheckingPermission = true
        defer { isCheckingPermission = false }
        var status = availability
        if status == .requestPermission {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            status = availability
        }
        cameraIssue = status == .ready ? nil : status
        scanning = status == .ready
    }
}

private struct FriendsLiveQRScanner: UIViewControllerRepresentable {
    let onScan: (String) -> Bool
    let onUnavailable: () -> Void

    func makeUIViewController(context: Context) -> Host {
        Host(onScan: onScan, onUnavailable: onUnavailable)
    }

    func updateUIViewController(_ controller: Host, context: Context) {
        controller.onScan = onScan
        controller.onUnavailable = onUnavailable
    }

    final class Host: UIViewController, DataScannerViewControllerDelegate {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true
        )
        var onScan: (String) -> Bool
        var onUnavailable: () -> Void
        private var accepted = false

        init(onScan: @escaping (String) -> Bool, onUnavailable: @escaping () -> Void) {
            self.onScan = onScan
            self.onUnavailable = onUnavailable
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func viewDidLoad() {
            super.viewDidLoad()
            scanner.delegate = self
            addChild(scanner)
            scanner.view.frame = view.bounds
            scanner.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(scanner.view)
            scanner.didMove(toParent: self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !accepted else { return }
            do { try scanner.startScanning() } catch { onUnavailable() }
        }

        override func viewWillDisappear(_ animated: Bool) {
            scanner.stopScanning()
            super.viewWillDisappear(animated)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for case let .barcode(barcode) in addedItems {
                guard !accepted, let value = barcode.payloadStringValue else { continue }
                if onScan(value) {
                    accepted = true
                    scanner.stopScanning()
                    break
                }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            onUnavailable()
        }
    }
}
