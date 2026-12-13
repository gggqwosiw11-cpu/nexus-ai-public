import AVFoundation
import Combine
import Speech

@MainActor
final class VoiceDictation: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var error: String?
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var update: ((String) -> Void)?
    private var requestID = UUID()

    func start(update: @escaping (String) -> Void) {
        guard !isRecording else { return }
        cancel()
        error = nil
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            error = "Speech recognition is unavailable."
            return
        }
        let id = UUID()
        requestID = id
        self.update = update
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            guard status == .authorized else {
                Task { @MainActor [weak self] in
                    guard let self, self.requestID == id else { return }
                    self.update = nil
                    self.error = "Allow speech recognition in Settings to use dictation."
                }
                return
            }
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                guard granted else {
                    Task { @MainActor [weak self] in
                        guard let self, self.requestID == id else { return }
                        self.update = nil
                        self.error = "Allow microphone access in Settings to use dictation."
                    }
                    return
                }
                Task { @MainActor [weak self] in
                    guard let self, self.requestID == id else { return }
                    self.begin(recognizer, id: id)
                }
            }
        }
    }

    private func begin(_ recognizer: SFSpeechRecognizer, id: UUID) {
        guard requestID == id else { return }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.record, mode: .measurement)
            try audio.setActive(true)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            self.request = request
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                cancel()
                error = "No microphone is available."
                return
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
            isRecording = true
            engine.prepare()
            try engine.start()
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                guard result != nil || error != nil else { return }
                let text = result?.bestTranscription.formattedString
                let finished = result?.isFinal == true
                Task { @MainActor [weak self] in
                    guard let self, self.requestID == id else { return }
                    if let text { self.update?(text) }
                    if finished || error != nil {
                        if error != nil && self.isRecording { self.error = "Dictation was interrupted." }
                        self.cancel()
                    }
                }
            }
        } catch {
            cancel()
            self.error = "Could not start speech recognition."
        }
    }

    func stop() {
        guard isRecording else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        isRecording = false
    }

    func cancel() {
        requestID = UUID()
        let hadAudio = request != nil
        stop()
        task?.cancel()
        request = nil
        task = nil
        update = nil
        isRecording = false
        if hadAudio { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    func dismissError() { error = nil }
}
