import SwiftUI
import NexCore
import NexUI

/// Format and quality controls of the audio tools.
struct AudioFormatForm: View {
    @Binding var settings: AudioOutputSettings
    var formats: [AudioFormat] = AudioFormat.allCases

    var body: some View {
        Picker("Format", selection: $settings.format) {
            ForEach(formats) { Text($0.title).tag($0) }
        }
        if settings.format.isLossy {
            Picker("Bitrate", selection: $settings.bitrate) {
                ForEach([48, 64, 96, 128, 160, 192, 256, 320], id: \.self) { Text("\($0) kbps").tag($0) }
            }
            Picker("Bitrate mode", selection: $settings.bitrateMode) {
                ForEach(AudioBitrateMode.allCases) { Text($0.title).tag($0) }
            }
        } else {
            Picker("Bit depth", selection: $settings.bitDepth) {
                ForEach(AudioBitDepth.allCases.filter { settings.format == .wav || settings.format == .caf || $0 != .b32 }) { Text($0.title).tag($0) }
            }
        }
        Picker("Sample rate", selection: $settings.sampleRate) {
            ForEach(AudioSampleRate.allCases.filter { !settings.format.isLossy || $0.rawValue <= 48_000 }) { Text($0.title).tag($0) }
        }
        Picker("Channels", selection: $settings.channels) {
            ForEach(AudioChannels.allCases) { Text($0.title).tag($0) }
        }
        Text(note).font(.caption).foregroundStyle(.secondary)
    }

    private var note: String {
        switch settings.format {
        case .m4a: "AAC in M4A plays everywhere. 128 kbps is fine for speech, 256 kbps for music."
        case .alac: "Apple Lossless: exact copy of the sound, about half the size of WAV."
        case .flac: "FLAC: lossless and widely supported outside Apple apps."
        case .wav: "Uncompressed. Big files, opens in every editor."
        case .aiff: "Uncompressed, Apple's classic format."
        case .caf: "Uncompressed Core Audio file, no size limit."
        case .mp3: "MP3 plays on everything. VBR gives the best quality for the size."
        case .ogg: "OGG Vorbis: open format, common in games and Linux apps."
        case .opus: "Opus: the best quality at low bitrates; great for speech (48 kbps is plenty)."
        case .m4r: "Ringtone for iPhone (at most 40 seconds). Add it with Files › Share › Use as Ringtone, or GarageBand."
        }
    }
}

/// Loudness, fades, silence, speed and split options.
struct AudioProcessingForm: View {
    @Binding var options: AudioOptions
    var showSplit = true

    var body: some View {
        Toggle("Normalize loudness", isOn: $options.normalize)
        if options.normalize {
            Picker("Target", selection: $options.targetLUFS) {
                Text("−14 LUFS (streaming)").tag(-14.0)
                Text("−16 LUFS (podcast)").tag(-16.0)
                Text("−19 LUFS (mono speech)").tag(-19.0)
                Text("−23 LUFS (broadcast)").tag(-23.0)
            }
        }
        MediaSlider(title: "Fade in", value: $options.fadeIn, range: 0...10, step: 0.5) { $0 == 0 ? "Off" : String(format: "%g s", $0) }
        MediaSlider(title: "Fade out", value: $options.fadeOut, range: 0...10, step: 0.5) { $0 == 0 ? "Off" : String(format: "%g s", $0) }
        Toggle("Remove silence at start and end", isOn: $options.removeSilence)
        if options.removeSilence || options.split == .silence {
            MediaSlider(title: "Silence below", value: $options.silenceThreshold, range: -70 ... -25, step: 5) { "\(Int($0)) dB" }
        }
        MediaSlider(title: "Speed", value: $options.speed, range: 0.5...2, step: 0.05) { String(format: "%gx", ($0 * 100).rounded() / 100) }
        if abs(options.speed - 1) > 0.001 {
            Toggle("Keep pitch", isOn: $options.keepPitch)
            Text(options.keepPitch ? "Faster or slower, same voice." : "Like a tape: faster sounds higher, slower sounds deeper.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if showSplit {
            Picker("Split", selection: $options.split) {
                ForEach(AudioSplitMode.allCases) { Text($0.title).tag($0) }
            }
            if options.split == .fixed {
                MediaSlider(title: "Piece length", value: $options.splitSeconds, range: 5...1800, step: 5) { MediaFormat.duration($0) }
            } else if options.split == .silence {
                MediaSlider(title: "Silence at least", value: $options.minSilence, range: 0.3...10, step: 0.1) { String(format: "%.1f s", $0) }
            }
        }
    }
}

/// Start and end of the part to keep.
struct AudioTrimForm: View {
    @Binding var trim: ClipRange?
    let duration: Double

    var body: some View {
        Toggle("Keep only a part", isOn: Binding(get: { trim != nil }, set: { trim = $0 ? ClipRange(start: 0, end: min(duration, 30)) : nil }))
        if let t = trim, duration > 0 {
            MediaSlider(title: "From", value: Binding(get: { t.start }, set: { trim?.start = min($0, (trim?.end ?? duration) - 0.1) }),
                        range: 0...max(duration, 0.1)) { MediaFormat.duration($0, precise: true) }
            MediaSlider(title: "To", value: Binding(get: { t.end }, set: { trim?.end = max($0, (trim?.start ?? 0) + 0.1) }),
                        range: 0...max(duration, 0.1)) { MediaFormat.duration($0, precise: true) }
            Text("Keeps \(MediaFormat.duration(t.duration, precise: true))").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Title, artist and album fields.
struct AudioTagFields: View {
    @Binding var tags: AudioTags
    var body: some View {
        TextField("Title", text: $tags.title)
        TextField("Artist", text: $tags.artist)
        TextField("Album", text: $tags.album)
    }
}
