import Combine
import Foundation

@MainActor final class FakeSpeech: SpeechOutput {
    let isPlaying = CurrentValueSubject<Bool, Never>(false)
    var spoken: [String] = []
    var audioCount = 0
    var paused = false
    var hold = false
    var failAudio = false
    var failSpeech = false
    var pending: CheckedContinuation<Void, Error>? {
        didSet { isPlaying.send(pending != nil) }
    }

    func playAudio(_ data: Data) async throws {
        audioCount += 1
        if failAudio { throw ClientError.message("Simulated playback error") }
        try await waitIfHeld()
    }
    func speak(_ text: String) async throws {
        spoken.append(text)
        if failSpeech { throw ClientError.message("Simulated speech error") }
        try await waitIfHeld()
    }
    private func waitIfHeld() async throws {
        if hold { try await withCheckedThrowingContinuation { pending = $0 } }
    }
    func release() { let done = pending; pending = nil; done?.resume() }
    func pause() { paused = pending != nil; isPlaying.send(false) }
    func resume() { paused = false; isPlaying.send(pending != nil) }
    func stop() { paused = false; let done = pending; pending = nil; done?.resume(throwing: CancellationError()) }
}
