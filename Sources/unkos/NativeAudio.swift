@preconcurrency import AVFoundation

final class NativeAudio {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var format: AVAudioFormat?
    private var queued = 0
    private var generation = 0
    private var muted: Bool
    private let schedule: (@escaping () -> Void) -> Void
    private let report: (String) -> Void
    private var reportedError = false

    init(muted: Bool, schedule: @escaping (@escaping () -> Void) -> Void, report: @escaping (String) -> Void) {
        self.muted = muted
        self.schedule = schedule
        self.report = report
        engine.attach(player)
    }

    func setMuted(_ muted: Bool) {
        self.muted = muted
        if muted { stop() }
    }

    func enqueue(_ pcm: UnsafeBufferPointer<Float>, rate: Int, channels: Int) -> Int {
        guard !muted, (1...2).contains(channels), (8000...48000).contains(rate),
              !pcm.isEmpty, pcm.count % channels == 0 else { return 0 }
        let frames = pcm.count / channels
        if format?.sampleRate != Double(rate) || format?.channelCount != AVAudioChannelCount(channels) || !engine.isRunning {
            stop()
            guard let output = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: AVAudioChannelCount(channels)) else { return 0 }
            engine.disconnectNodeOutput(player)
            do {
                try engine.connectNode(player, to: engine.mainMixerNode, format: output)
                #if os(iOS)
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, options: [.mixWithOthers])
                try session.setActive(true)
                #endif
                try engine.start()
                try player.playAudio(at: nil)
                format = output
                report("Audio output active (\(rate) Hz, \(channels) channel\(channels == 1 ? "" : "s"))")
                reportedError = false
            } catch {
                if !reportedError { report("Audio output: " + error.localizedDescription) }
                reportedError = true
                return 0
            }
        }
        guard queued + frames <= rate / 3, let format,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let destination = buffer.floatChannelData else { return queued }
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<channels {
            for frame in 0..<frames { destination[channel][frame] = pcm[frame * channels + channel] }
        }
        queued += frames
        let current = generation
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            self?.schedule { [weak self] in
                guard let self, self.generation == current else { return }
                self.queued = max(0, self.queued - frames)
            }
        }
        return queued
    }

    func stop() {
        generation += 1
        queued = 0
        player.stop()
        engine.stop()
        format = nil
    }
}
