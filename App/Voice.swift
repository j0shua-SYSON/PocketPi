import SwiftUI
import Speech
import AVFoundation

/// Push-to-talk dictation for the composer. Recognition stays on the device when the language supports it.
@MainActor @Observable final class Dictation {
    enum Phase: Equatable { case idle, starting, listening }
    /// The dictation holding the microphone, so Read Aloud can end it before taking the audio session.
    private(set) static weak var active: Dictation?
    private(set) var phase = Phase.idle
    private(set) var transcript = ""
    private(set) var problem: String?
    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var claimedSession = false
    var isActive: Bool { phase != .idle }

    func toggle() { if isActive { stop() } else { Task { await start() } } }

    func start() async {
        guard phase == .idle else { return }
        phase = .starting; transcript = ""; problem = nil
        generation += 1
        let attempt = generation
        let speech = await Self.authorize()
        guard attempt == generation, phase == .starting else { return }
        guard speech == .authorized else { fail(String(localized:"Allow Speech Recognition for PocketPi in Settings to dictate.")); return }
        guard await AVAudioApplication.requestRecordPermission() else { fail(String(localized:"Allow microphone access for PocketPi in Settings to dictate.")); return }
        guard attempt == generation, phase == .starting else { return }
        // Kept for the whole session: a recognizer released mid-task can cancel it.
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else { fail(String(localized:"Speech recognition isn’t available right now.")); return }
        ReadAloud.shared.stop(releasing:false)
        do {
            let session = AVAudioSession.sharedInstance()
            claimedSession = true
            try session.setCategory(.record,mode:.measurement,options:.duckOthers)
            try session.setActive(true,options:.notifyOthersOnDeactivation)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
            let engine = AVAudioEngine()
            guard Self.tap(engine.inputNode,into:request) else { fail(String(localized:"No microphone is available.")); return }
            // Recorded before starting, so a failed start still removes the tap and stops the engine.
            self.recognizer = recognizer; self.engine = engine; self.request = request
            engine.prepare()
            try engine.start()
            task = Self.recognize(recognizer,request) { [weak self] text,done in
                DispatchQueue.main.async { self?.receive(text,done:done,attempt:attempt) }
            }
            // A call, Siri or another app taking the audio route ends dictation instead of leaving it stuck listening.
            let center = NotificationCenter.default
            for name in [AVAudioSession.interruptionNotification,AVAudioSession.mediaServicesWereResetNotification,
                         Notification.Name.AVAudioEngineConfigurationChange] {
                observers.append(center.addObserver(forName:name,object:nil,queue:.main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.stop() }
                })
            }
            Self.active = self
            phase = .listening
        } catch { fail(error.localizedDescription) }
    }

    /// Stops listening; the words heard so far stay in the draft.
    func stop() {
        request?.endAudio()
        finish()
    }

    private func receive(_ text:String?,done:Bool,attempt:Int) {
        guard attempt == generation else { return }
        if let text { transcript = text }
        if done { finish() }
    }
    private func fail(_ message:String) {
        problem = message
        finish()
    }
    private func finish() {
        generation += 1
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        task?.cancel(); task = nil
        if let engine {
            engine.inputNode.removeTap(onBus:0)
            engine.stop()
        }
        engine = nil; request = nil; recognizer = nil
        if Self.active === self { Self.active = nil }
        if claimedSession { claimedSession = false; AudioSessionReset.release() }
        phase = .idle
    }

    // Built outside the main actor: authorization, audio buffers and recognition results arrive on background threads.
    nonisolated private static func authorize() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning:$0) }
        }
    }
    nonisolated private static func tap(_ input:AVAudioInputNode,into request:SFSpeechAudioBufferRecognitionRequest) -> Bool {
        let format = input.outputFormat(forBus:0)
        // Installing a tap with an empty format raises an Objective-C exception, so check first.
        guard format.sampleRate > 0, format.channelCount > 0 else { return false }
        input.installTap(onBus:0,bufferSize:1024,format:format) { buffer,_ in request.append(buffer) }
        return true
    }
    nonisolated private static func recognize(_ recognizer:SFSpeechRecognizer,_ request:SFSpeechAudioBufferRecognitionRequest,
                                              update:@escaping @Sendable (String?,Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with:request) { result,error in
            update(result?.bestTranscription.formattedString,result?.isFinal == true || error != nil)
        }
    }
}

/// Reads Pi's replies aloud with the system voice for the current language.
@MainActor @Observable final class ReadAloud: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = ReadAloud()
    private(set) var speaking: String?
    private let synthesizer = AVSpeechSynthesizer()
    /// The utterance being spoken; callbacks for one that was replaced or stopped are ignored.
    @ObservationIgnored private var current: ObjectIdentifier?
    override init() {
        super.init()
        synthesizer.delegate = self
    }
    /// `key` identifies the reply (its Markdown); `text` is what is spoken.
    func toggle(_ key:String,text:String) {
        if speaking == key { stop(); return }
        let spoken = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !spoken.isEmpty else { return }
        // Playback and recording can't share the session; reading wins because it was asked for last.
        Dictation.active?.stop()
        current = nil
        synthesizer.stopSpeaking(at:.immediate)
        try? AVAudioSession.sharedInstance().setCategory(.playback,mode:.spokenAudio,options:.duckOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string:spoken)
        utterance.voice = AVSpeechSynthesisVoice(language:Locale.preferredLanguages.first)
        current = ObjectIdentifier(utterance)
        speaking = key
        synthesizer.speak(utterance)
    }
    /// `releasing: false` leaves the audio session to a caller that's about to configure it (dictation).
    func stop(releasing:Bool = true) {
        let wasSpeaking = current != nil
        current = nil; speaking = nil
        synthesizer.stopSpeaking(at:.immediate)
        if wasSpeaking && releasing { AudioSessionReset.release() }
    }
    nonisolated func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,didFinish utterance:AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.done(id) }
    }
    nonisolated func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer,didCancel utterance:AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.done(id) }
    }
    private func done(_ id:ObjectIdentifier) {
        guard id == current else { return }
        current = nil; speaking = nil
        AudioSessionReset.release()
    }
}

/// Hands the audio session back so the browser and other apps play normally again.
@MainActor enum AudioSessionReset {
    static func release() {
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false,options:.notifyOthersOnDeactivation)
        try? session.setCategory(.soloAmbient,mode:.default)
    }
}
