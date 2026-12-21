import AVFoundation
import Combine
import SwiftUI
import UIKit

struct AttachmentCamera: View {
    let autoSend: Bool
    let finished: (StagedImage) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var camera: AttachmentCameraSession
    @State private var visible = true
    @State private var draggingZoom = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if !autoSend, let photo = camera.photo, let image = UIImage(data: photo.data) {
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
                if camera.photo == nil, camera.ready, camera.availableZoom?.canAdjust == true {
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
        .onChange(of: camera.photo?.id) { _ in
            if autoSend, let photo = camera.photo { finish(photo) }
        }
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
        let value = "\(Double(camera.zoom).formatted(.number.precision(.fractionLength(1))))×"
        return HStack(spacing: 10) {
            Slider(value: Binding(get: { camera.zoomPosition }, set: {
                camera.setZoom($0, continuous: draggingZoom)
            }), onEditingChanged: { draggingZoom = $0 })
            .tint(.white)
            .accessibilityLabel("Camera zoom")
            .accessibilityValue(Text(value))
            .accessibilityIdentifier("cameraZoomSlider")
            Text(value).font(.subheadline.monospacedDigit().weight(.semibold))
                .frame(minWidth: 46, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .frame(maxWidth: 256)
        .background { GlassSurface(material: .frosted, radius: 26) }
        .disabled(camera.capturing)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            GlassIconButton(symbol: "chevron.left", label: "Close camera") {
                visible = false
                dismiss()
            }
            Spacer(minLength: 0)
            if !autoSend, let photo = camera.photo {
                Button("Retake") {
                    camera.photo = nil
                    camera.start()
                }
                .frame(minHeight: 44)
                Spacer(minLength: 0)
                GlassButton(title: "Use Photo", symbol: "checkmark", prominent: true) {
                    finish(photo)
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
                .disabled(!camera.ready || camera.capturing || camera.photo != nil)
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

    private func finish(_ photo: StagedImage) {
        guard visible else { return }
        visible = false
        dismiss()
        finished(photo)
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

final class AttachmentCameraSession: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, Identifiable {
    let session = AVCaptureSession()
    @Published private(set) var ready = false
    @Published private(set) var capturing = false
    @Published private(set) var permissionDenied = false
    @Published private(set) var message: String?
    @Published private(set) var canSwitch = false
    @Published private(set) var hasFlash = false
    @Published private(set) var canRetry = false
    @Published private(set) var availableZoom: CameraZoomRange?
    @Published private(set) var zoom: CGFloat = 1
    @Published var flash = false
    @Published var photo: StagedImage?

    private let queue = DispatchQueue(label: "nexus.attachments.camera", qos: .userInitiated)
    private let photoQueue = DispatchQueue(label: "nexus.attachments.photo", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private var input: AVCaptureDeviceInput?
    private var pendingPhoto: Result<StagedImage, Error>?
    private var photoCaptureFinished = false
    private var captureID: Int64?
    private var pendingZoom: (position: Double, ramped: Bool)?
    private var zoomUpdate: Task<Void, Never>?

    func prepareForPresentation() {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        queue.async {
            guard self.input == nil, let device = self.device(at: .back) ?? self.device(at: .front) else { return }
            _ = self.configure(device)
        }
    }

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
        discardZoom()
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    func denyPermission() {
        ready = false
        permissionDenied = true
        message = "Allow camera access in Settings to take a photo."
    }

    func interrupted() {
        ready = false
        discardZoom()
        message = "Camera paused. It will resume when available."
    }

    func runtimeError() {
        ready = false
        discardZoom()
        canRetry = true
        message = "Camera stopped. Choose Restart camera to try again."
    }

    func switchCamera() {
        guard !capturing else { return }
        ready = false
        discardZoom()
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

    var zoomPosition: Double {
        guard let range = availableZoom else { return 0 }
        return range.position(for: zoom * range.wideFactor)
    }

    func setZoom(_ position: Double, continuous: Bool) {
        guard ready, !capturing, position.isFinite, let range = availableZoom, range.canAdjust else { return }
        let factor = range.factor(at: position)
        zoom = factor / range.wideFactor
        pendingZoom = (range.position(for: factor), !continuous)
        guard zoomUpdate == nil else { return }
        zoomUpdate = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 33_000_000) } catch { return }
            self?.flushZoom()
        }
    }

    func pinchZoom(_ scale: CGFloat) {
        guard scale.isFinite, scale > 0, let range = availableZoom else { return }
        setZoom(range.position(for: zoom * range.wideFactor * scale), continuous: true)
    }

    private func discardZoom() {
        zoomUpdate?.cancel()
        zoomUpdate = nil
        pendingZoom = nil
    }

    private func flushZoom() {
        let request = pendingZoom
        discardZoom()
        guard let request, ready else { return }
        queue.async {
            guard let device = self.input?.device, self.session.isRunning else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if device.isRampingVideoZoom { device.cancelVideoZoomRamp() }
                let range = self.zoomRange(device)
                let factor = range.factor(at: request.position)
                if request.ramped { device.ramp(toVideoZoomFactor: factor, withRate: 6) }
                else { device.videoZoomFactor = factor }
            } catch {
                self.publishStatus()
                DispatchQueue.main.async { self.message = "Couldn’t change the camera zoom." }
            }
        }
    }

    func capture() {
        guard ready, !capturing else { return }
        if let position = pendingZoom?.position { pendingZoom = (position, false) }
        flushZoom()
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
            self.photoCaptureFinished = false
            let settings = AVCapturePhotoSettings()
            self.captureID = settings.uniqueID
            settings.photoQualityPrioritization = .speed
            settings.isAutoStillImageStabilizationEnabled = false
            if flash, self.input?.device.isFlashAvailable == true, self.output.supportedFlashModes.contains(.on) {
                settings.flashMode = .on
            }
            self.output.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let id = photo.resolvedSettings.uniqueID
        guard error == nil, let data = photo.fileDataRepresentation() else {
            queue.async {
                guard self.captureID == id else { return }
                self.pendingPhoto = .failure(error ?? WorkspaceError.invalidImage)
                self.finishPhotoIfReady()
            }
            return
        }
        photoQueue.async {
            let result = Result { try ImagePreparation.prepare(data, name: "Camera photo") }
            self.queue.async {
                guard self.captureID == id else { return }
                self.pendingPhoto = result
                self.finishPhotoIfReady()
            }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        queue.async {
            guard self.captureID == resolvedSettings.uniqueID else { return }
            if let error { self.pendingPhoto = .failure(error) }
            self.photoCaptureFinished = true
            self.finishPhotoIfReady()
        }
    }

    private func finishPhotoIfReady() {
        guard photoCaptureFinished, let result = pendingPhoto else { return }
        captureID = nil
        pendingPhoto = nil
        photoCaptureFinished = false
        switch result {
        case .success(let photo):
            // Leave the preview session warm while the user reviews the capture.
            DispatchQueue.main.async {
                self.ready = false
                self.capturing = false
                self.message = nil
                self.photo = photo
            }
        case .failure:
            fail("Couldn’t capture the photo. Try the shutter again.", retry: !session.isRunning)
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
        output.maxPhotoQualityPrioritization = .speed
        input = replacement
        if (try? device.lockForConfiguration()) != nil {
            let range = zoomRange(device)
            device.videoZoomFactor = range.initialFactor
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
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
            self.availableZoom = range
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

    var initialFactor: CGFloat { clamp(wideFactor * 0.5) }
    var canAdjust: Bool { maximum > minimum }

    func factor(at position: Double) -> CGFloat {
        guard canAdjust else { return minimum }
        let normalized = min(1, max(0, position))
        return clamp(minimum * CGFloat(pow(Double(maximum / minimum), normalized)))
    }

    func position(for factor: CGFloat) -> Double {
        guard canAdjust else { return 0 }
        return log(Double(clamp(factor) / minimum)) / log(Double(maximum / minimum))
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
