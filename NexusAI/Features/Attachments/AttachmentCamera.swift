import AVFoundation
import Combine
import SwiftUI
import UIKit

struct AttachmentCamera: View {
    let finished: (StagedImage) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var camera = AttachmentCameraSession()
    @State private var visible = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let photo = camera.photo, let image = UIImage(data: photo.data) {
                Image(uiImage: image).resizable().scaledToFit()
                    .accessibilityLabel("Captured photo")
                    .accessibilityIdentifier("cameraPhotoReview")
            } else {
                CameraPreview(session: camera.session, pinch: camera.pinchZoom)
                    .ignoresSafeArea().accessibilityHidden(true)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 12) {
                if let message = camera.message {
                    VStack(spacing: 4) {
                        Text(message).multilineTextAlignment(.center).accessibilityIdentifier("cameraStatus")
                        if camera.permissionDenied {
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            }.frame(minHeight: 44)
                        }
                    }
                    .workspaceFont(.footnote).padding(10)
                    .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 12))
                }
                if camera.photo == nil, camera.ready {
                    zoomControls
                }
                controls
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background { GlassSurface(material: .frosted, radius: 22) }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: camera.photo?.id)
        .task { await resume() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { Task { await resume() } }
            else if phase == .background { camera.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.wasInterruptedNotification, object: camera.session).receive(on: RunLoop.main)) { _ in
            camera.interrupted()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.interruptionEndedNotification, object: camera.session).receive(on: RunLoop.main)) { _ in
            if scenePhase == .active { Task { await resume() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureSession.runtimeErrorNotification, object: camera.session).receive(on: RunLoop.main)) { _ in
            camera.runtimeError()
        }
        .onDisappear {
            visible = false
            camera.stop()
        }
    }

    private var zoomControls: some View {
        HStack(spacing: 4) {
            ForEach(camera.zoomPresets, id: \.self) { preset in
                let selected = abs(camera.zoom - preset) < 0.05
                Button { camera.setZoom(preset) } label: {
                    Text("\(Double(preset).formatted(.number.precision(.fractionLength(0...1))))×")
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(selected ? .black : .white)
                        .frame(minWidth: 44, minHeight: 44)
                        .background(selected ? Color.white : .clear, in: Capsule())
                }
                .buttonStyle(GlassPress())
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background { GlassSurface(material: .frosted, radius: 26) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Camera zoom")
        .accessibilityValue(Text("\(Double(camera.zoom).formatted(.number.precision(.fractionLength(0...1))))×"))
        .disabled(camera.capturing)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            GlassIconButton(symbol: "chevron.left", label: "Close camera") { dismiss() }
            Spacer(minLength: 0)
            if let photo = camera.photo {
                Button("Retake") {
                    camera.photo = nil
                    camera.start()
                }
                .frame(minHeight: 44)
                Spacer(minLength: 0)
                GlassButton(title: "Use Photo", symbol: "checkmark", prominent: true) {
                    finished(photo)
                    dismiss()
                }
            } else {
                Button(action: camera.capture) {
                    ZStack {
                        Circle().strokeBorder(.white.opacity(0.68), lineWidth: 2)
                        if camera.capturing { ProgressView().tint(.white) }
                        else { Circle().fill(.white).padding(6) }
                    }
                    .frame(width: 64, height: 64)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Take photo")
                .disabled(!camera.ready || camera.capturing)
                .opacity(camera.ready ? 1 : 0.45)
                Spacer(minLength: 0)
                Menu {
                    if camera.canSwitch {
                        Button(action: camera.switchCamera) {
                            Label("Switch camera", systemImage: "arrow.triangle.2.circlepath.camera")
                        }
                    }
                    if camera.hasFlash {
                        Button { camera.flash.toggle() } label: {
                            Label(camera.flash ? "Turn flash off" : "Turn flash on",
                                  systemImage: camera.flash ? "bolt.slash" : "bolt")
                        }
                    }
                    if !camera.ready, camera.canRetry {
                        Button(action: camera.start) { Label("Restart camera", systemImage: "arrow.clockwise") }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .accessibilityLabel("Camera options")
                .disabled(camera.capturing || (!camera.canSwitch && !camera.hasFlash && !camera.canRetry))
            }
        }
    }

    private func resume() async {
        guard visible, camera.photo == nil else { return }
        guard AVCaptureDevice.default(for: .video) != nil else {
            camera.start()
            return
        }
        let permission = AVCaptureDevice.authorizationStatus(for: .video)
        var allowed = permission == .authorized
        if permission == .notDetermined { allowed = await AVCaptureDevice.requestAccess(for: .video) }
        guard visible, scenePhase != .background, !Task.isCancelled else { return }
        if allowed { camera.start() }
        else { camera.denyPermission() }
    }
}

private final class AttachmentCameraSession: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    @Published private(set) var ready = false
    @Published private(set) var capturing = false
    @Published private(set) var permissionDenied = false
    @Published private(set) var message: String?
    @Published private(set) var canSwitch = false
    @Published private(set) var hasFlash = false
    @Published private(set) var canRetry = false
    @Published private(set) var zoomPresets: [CGFloat] = []
    @Published private(set) var zoom: CGFloat = 1
    @Published var flash = false
    @Published var photo: StagedImage?

    private let queue = DispatchQueue(label: "nexus.attachments.camera", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private var input: AVCaptureDeviceInput?
    private var pendingPhoto: Result<StagedImage, Error>?

    func start() {
        message = nil
        permissionDenied = false
        queue.async {
            if self.input == nil {
                let device = self.device(at: .back) ?? self.device(at: .front)
                guard let device else {
                    self.fail("This device has no available camera.")
                    return
                }
                guard self.configure(device) else {
                    self.fail("Couldn’t configure the camera.", retry: true)
                    return
                }
            }
            if !self.session.isRunning { self.session.startRunning() }
            self.publishStatus()
        }
    }

    func stop() {
        ready = false
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    func denyPermission() {
        ready = false
        permissionDenied = true
        message = "Allow camera access in Settings to take a photo."
    }

    func interrupted() {
        ready = false
        message = "Camera paused. It will resume when available."
    }

    func runtimeError() {
        ready = false
        canRetry = true
        message = "Camera stopped. Choose Restart camera to try again."
    }

    func switchCamera() {
        guard !capturing else { return }
        ready = false
        flash = false
        queue.async {
            guard let input = self.input,
                  let alternate = self.device(at: input.device.position == .back ? .front : .back),
                  self.configure(alternate) else {
                if self.session.isRunning { self.publishStatus() }
                else { self.fail("Couldn’t switch cameras.", retry: true) }
                return
            }
            self.publishStatus()
        }
    }

    func setZoom(_ displayed: CGFloat) {
        changeZoom(ramped: true) { _, range in displayed * range.wideFactor }
    }

    func pinchZoom(_ scale: CGFloat) {
        guard scale.isFinite, scale > 0 else { return }
        changeZoom(ramped: false) { device, _ in device.videoZoomFactor * scale }
    }

    private func changeZoom(ramped: Bool, target: @escaping (AVCaptureDevice, CameraZoomRange) -> CGFloat) {
        guard ready, !capturing else { return }
        queue.async {
            guard let device = self.input?.device, self.session.isRunning else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if device.isRampingVideoZoom { device.cancelVideoZoomRamp() }
                let range = self.zoomRange(device)
                let factor = range.clamp(target(device, range))
                if ramped { device.ramp(toVideoZoomFactor: factor, withRate: 6) }
                else { device.videoZoomFactor = factor }
                DispatchQueue.main.async {
                    self.zoom = factor / range.wideFactor
                    self.zoomPresets = range.presets
                }
            } catch {
                self.fail("Couldn’t change the camera zoom.")
            }
        }
    }

    func capture() {
        guard ready, !capturing else { return }
        capturing = true
        message = nil
        let flash = flash
        queue.async {
            guard self.session.isRunning, let connection = self.output.connection(with: .video),
                  connection.isActive, connection.isEnabled else {
                self.fail("The camera isn’t ready. Try again.", retry: true)
                return
            }
            if connection.isVideoOrientationSupported { connection.videoOrientation = .portrait }
            self.pendingPhoto = nil
            let settings = AVCapturePhotoSettings()
            if flash, self.input?.device.isFlashAvailable == true, self.output.supportedFlashModes.contains(.on) {
                settings.isAutoStillImageStabilizationEnabled = false
                settings.flashMode = .on
            }
            self.output.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let result = Result {
            if let error { throw error }
            guard let data = photo.fileDataRepresentation() else { throw WorkspaceError.invalidImage }
            return try ImagePreparation.prepare(data, name: "Camera photo")
        }
        queue.async { self.pendingPhoto = result }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        queue.async {
            defer { self.pendingPhoto = nil }
            guard error == nil, case let .success(photo)? = self.pendingPhoto else {
                self.fail("Couldn’t capture the photo. Try the shutter again.", retry: !self.session.isRunning)
                return
            }
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async {
                self.ready = false
                self.capturing = false
                self.message = nil
                self.photo = photo
            }
        }
    }

    private func device(at position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = position == .back
            ? [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
            : [.builtInWideAngleCamera]
        return types.lazy.compactMap { AVCaptureDevice.default($0, for: .video, position: position) }.first
    }

    private func zoomRange(_ device: AVCaptureDevice) -> CameraZoomRange {
        let wideIndex = device.constituentDevices.firstIndex { $0.deviceType == .builtInWideAngleCamera }
        let factors = device.virtualDeviceSwitchOverVideoZoomFactors
        let wideFactor = wideIndex.flatMap { index in
            index > 0 && index <= factors.count ? CGFloat(factors[index - 1].doubleValue) : nil
        } ?? 1
        return CameraZoomRange(
            minimum: max(1, device.minAvailableVideoZoomFactor),
            maximum: min(device.maxAvailableVideoZoomFactor, device.activeFormat.videoMaxZoomFactor),
            wideFactor: wideFactor
        )
    }

    private func configure(_ device: AVCaptureDevice) -> Bool {
        guard let replacement = try? AVCaptureDeviceInput(device: device) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
        let previous = input
        if let previous { session.removeInput(previous) }
        guard session.canAddInput(replacement) else {
            if let previous, session.canAddInput(previous) { session.addInput(previous) }
            return false
        }
        session.addInput(replacement)
        if session.outputs.isEmpty {
            guard session.canAddOutput(output) else {
                session.removeInput(replacement)
                return false
            }
            session.addOutput(output)
        }
        input = replacement
        if (try? device.lockForConfiguration()) != nil {
            let range = zoomRange(device)
            device.videoZoomFactor = range.clamp(range.wideFactor)
            device.unlockForConfiguration()
        }
        return true
    }

    private func publishStatus() {
        let running = session.isRunning
        let switchable = device(at: .front) != nil && device(at: .back) != nil
        let flashAvailable = input?.device.hasFlash == true && output.supportedFlashModes.contains(.on)
        let range = input.map { zoomRange($0.device) }
        let factor = input?.device.videoZoomFactor ?? 1
        DispatchQueue.main.async {
            self.ready = running
            self.canSwitch = switchable
            self.hasFlash = flashAvailable
            self.zoomPresets = range?.presets ?? []
            self.zoom = factor / (range?.wideFactor ?? 1)
            self.canRetry = !running
            self.message = running ? nil : "Couldn’t start the camera."
        }
    }

    private func fail(_ message: String, retry: Bool = false) {
        let running = session.isRunning && output.connection(with: .video)?.isActive == true
        DispatchQueue.main.async {
            self.ready = running
            self.capturing = false
            self.canRetry = retry
            self.message = message
        }
    }
}

struct CameraZoomRange {
    let minimum: CGFloat
    let maximum: CGFloat
    let wideFactor: CGFloat

    var presets: [CGFloat] {
        [0.5, 1, 2, 3].filter { preset in
            let factor = preset * wideFactor
            return factor >= minimum - 0.001 && factor <= maximum + 0.001
        }
    }

    func clamp(_ factor: CGFloat) -> CGFloat { min(maximum, max(minimum, factor)) }
}

private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let pinch: (CGFloat) -> Void

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.preview.session = session
        view.preview.videoGravity = .resizeAspectFill
        view.pinch = pinch
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: view, action: #selector(PreviewView.zoom(_:))))
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) { uiView.pinch = pinch }

    final class PreviewView: UIView {
        var pinch: ((CGFloat) -> Void)?
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        @objc func zoom(_ gesture: UIPinchGestureRecognizer) {
            guard gesture.state == .changed else { return }
            pinch?(gesture.scale)
            gesture.scale = 1
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let connection = preview.connection, connection.isVideoOrientationSupported {
                connection.videoOrientation = .portrait
            }
        }
    }
}
