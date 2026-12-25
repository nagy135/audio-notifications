import AVFoundation
import Combine
import Foundation

@MainActor protocol SpeechOutput: AnyObject {
    var isPlaying: CurrentValueSubject<Bool, Never> { get }
    func playAudio(_ data: Data) async throws
    func speak(_ text: String) async throws
    func pause()
    func resume()
    func stop()
}

@MainActor final class SpeechPlayer: NSObject, SpeechOutput, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    let isPlaying = CurrentValueSubject<Bool, Never>(false)
    private let mute: SpeechMute
    private let synthesizer = AVSpeechSynthesizer()
    private var utterance: AVSpeechUtterance?
    private var player: AVAudioPlayer?
    private var paused = false
    private var continuation: CheckedContinuation<Void, Error>?

    init(mute: SpeechMute) {
        self.mute = mute
        super.init()
        synthesizer.delegate = self
    }

    func playAudio(_ data: Data) async throws {
        try Task.checkCancellation()
        let audio = try AVAudioPlayer(data: data)
        guard audio.prepareToPlay() else { throw ClientError.message("Could not prepare Kokoro audio.") }
        player = audio
        audio.delegate = self
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            mute.begin()
            if audio.play() {
                isPlaying.send(true)
            } else {
                finish(.failure(ClientError.message("Could not play Kokoro audio.")))
            }
        }
    }

    func speak(_ text: String) async throws {
        try Task.checkCancellation()
        let speech = AVSpeechUtterance(string: text)
        speech.voice = AVSpeechSynthesisVoice(language: "en-US")
        guard speech.voice != nil else { throw ClientError.message("Install an English voice in macOS Accessibility → Read & Speak.") }
        utterance = speech
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            synthesizer.speak(speech)
        }
    }

    func pause() {
        guard continuation != nil else { return }
        paused = true
        isPlaying.send(false)
        player?.pause()
        if utterance != nil && !synthesizer.pauseSpeaking(at: .immediate) {
            // Speech may still be starting. Stop it and retry when the microphone is free.
            stop()
        }
        mute.end()
    }

    func resume() {
        guard paused else { return }
        paused = false
        mute.begin()
        if let player {
            if player.play() {
                isPlaying.send(true)
            } else {
                finish(.failure(ClientError.message("Could not resume Kokoro audio.")))
            }
        } else if synthesizer.continueSpeaking() {
            isPlaying.send(true)
        } else {
            stop()
        }
    }

    func stop() {
        let oldPlayer = player
        player = nil
        utterance = nil
        oldPlayer?.stop()
        synthesizer.stopSpeaking(at: .immediate)
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<Void, Error>) {
        isPlaying.send(false)
        mute.end()
        paused = false
        let pending = continuation
        continuation = nil
        player = nil
        utterance = nil
        pending?.resume(with: result)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard self.player === player else { return }
            self.finish(flag ? .success(()) : .failure(ClientError.message("Kokoro playback failed.")))
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            guard self.player === player else { return }
            self.finish(.failure(ClientError.message("Kokoro audio could not be decoded.")))
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.utterance === utterance, !self.paused else { return }
            self.mute.begin()
            self.isPlaying.send(true)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.utterance === utterance else { return }
            self.finish(.success(()))
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.utterance === utterance else { return }
            self.finish(.failure(ClientError.message("macOS speech was interrupted.")))
        }
    }
}
