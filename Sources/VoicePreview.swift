import AVFoundation
import Foundation

/// Short-lived player for the settings "试听" buttons. Uses the same
/// AVAudioEngine + AVAudioUnitTimePitch chain as SpeechSpeaker so the preview
/// reflects the configured pitch, but keeps its own lifecycle.
final class VoicePreviewPlayer {
    static let shared = VoicePreviewPlayer()

    private var engine: AVAudioEngine?
    private var node: AVAudioPlayerNode?
    private var token = UUID()
    private var pending: ((Bool) -> Void)?

    private init() {}

    func stop() {
        token = UUID()
        node?.stop()
        engine?.stop()
        node = nil
        engine = nil
        if let pending {
            self.pending = nil
            pending(false)
        }
    }

    /// Synthesises nothing itself; plays an existing WAV with a pitch offset
    /// and resolves when playback finishes or is stopped.
    func play(url: URL, pitchCents: Float, warmEQ: Bool = true) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async {
                self.stop()
                guard let file = try? AVAudioFile(forReading: url) else {
                    continuation.resume(returning: false)
                    return
                }
                let engine = AVAudioEngine()
                let node = AVAudioPlayerNode()
                let pitch = AVAudioUnitTimePitch()
                pitch.pitch = pitchCents
                pitch.rate = 1.0
                let eq = AVAudioUnitEQ(numberOfBands: 2)
                if let low = eq.bands.first {
                    low.filterType = .lowShelf
                    low.frequency = 180
                    low.gain = 2.0
                    low.bandwidth = 1.0
                    low.bypass = !warmEQ
                }
                if eq.bands.count > 1 {
                    let high = eq.bands[1]
                    high.filterType = .highShelf
                    high.frequency = 4800
                    high.gain = -1.5
                    high.bandwidth = 1.0
                    high.bypass = !warmEQ
                }
                engine.attach(node)
                engine.attach(pitch)
                engine.attach(eq)
                let format = file.processingFormat
                engine.connect(node, to: pitch, format: format)
                engine.connect(pitch, to: eq, format: format)
                engine.connect(eq, to: engine.mainMixerNode, format: format)
                engine.prepare()
                do {
                    try engine.start()
                } catch {
                    Log.warn("voice preview engine failed: \(error.localizedDescription)")
                    continuation.resume(returning: false)
                    return
                }
                let currentToken = UUID()
                self.token = currentToken
                self.engine = engine
                self.node = node
                self.pending = { continuation.resume(returning: $0) }
                node.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    DispatchQueue.main.async {
                        guard let self, self.token == currentToken else { return }
                        self.token = UUID()
                        node.stop()
                        engine.stop()
                        self.node = nil
                        self.engine = nil
                        if let pending = self.pending {
                            self.pending = nil
                            pending(true)
                        }
                    }
                }
                node.play()
            }
        }
    }
}
