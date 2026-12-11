import SwiftUI
import NexCore
import NexUI

/// Which parts of the video options a tool shows.
struct VideoFormSections: OptionSet {
    let rawValue: Int
    static let format = VideoFormSections(rawValue: 1 << 0)     // container + codec
    static let size = VideoFormSections(rawValue: 1 << 1)       // quality / bitrate / target size
    static let picture = VideoFormSections(rawValue: 1 << 2)    // resolution, fps, HDR
    static let transform = VideoFormSections(rawValue: 1 << 3)  // rotate, flip, crop
    static let speed = VideoFormSections(rawValue: 1 << 4)
    static let audio = VideoFormSections(rawValue: 1 << 5)
    static let all: VideoFormSections = [.format, .size, .picture, .transform, .speed, .audio]
}

/// The options form shared by the video tools.
struct VideoOptionsForm: View {
    @Binding var options: VideoOptions
    var sections: VideoFormSections
    var sourceIsHDR = false

    var body: some View {
        if sections.contains(.format) {
            Picker("Format", selection: $options.container) {
                ForEach(VideoContainer.allCases) { Text($0.title).tag($0) }
            }
            .disabled(options.codec.isProRes)
            Picker("Codec", selection: $options.codec) {
                ForEach(VideoCodec.allCases) { Text($0.title).tag($0) }
            }
            .onChange(of: options.codec) { if options.codec.isProRes { options.container = .mov } }
            if options.codec.isProRes {
                Text("ProRes is for editing: big files, MOV only.").font(.caption).foregroundStyle(.secondary)
            } else if options.container == .webm {
                Text("WebM always uses VP9 video and Opus sound (encoded on the CPU, slower than MP4).").font(.caption).foregroundStyle(.secondary)
            } else if options.container == .mkv {
                Text("MKV holds the same H.264 or HEVC video as MP4; some Apple apps can't open it.").font(.caption).foregroundStyle(.secondary)
            }
        }
        if sections.contains(.size), !options.codec.isProRes {
            Picker("Size by", selection: $options.sizeMode) {
                ForEach(VideoSizeMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            switch options.sizeMode {
            case .quality:
                MediaSlider(title: "Quality", value: $options.quality, range: 0...1, format: Self.qualityText)
            case .bitrate:
                Stepper(value: $options.bitrateKbps, in: 200...100_000, step: options.bitrateKbps < 2000 ? 100 : 500) {
                    HStack { Text("Video bitrate"); Spacer(); Text(MediaFormat.bitrate(Double(options.bitrateKbps * 1000))).monospacedDigit().foregroundStyle(.secondary) }
                }
            case .targetSize:
                HStack {
                    Text("Target size")
                    Spacer()
                    TextField("MB", value: $options.targetMB, format: .number.precision(.fractionLength(0...1)))
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 80)
                    Text("MB").foregroundStyle(.secondary)
                }
                Text("Lowers the resolution when the size is too small for a clean picture.").font(.caption).foregroundStyle(.secondary)
            }
        }
        if sections.contains(.picture) {
            Picker("Resolution", selection: $options.resolution) {
                ForEach(VideoResolution.allCases) { Text($0.title).tag($0) }
            }
            if options.resolution == .custom {
                HStack {
                    TextField("Width", value: $options.customWidth, format: .number).keyboardType(.numberPad)
                    Text("×").foregroundStyle(.secondary)
                    TextField("Height", value: $options.customHeight, format: .number).keyboardType(.numberPad)
                }
                .multilineTextAlignment(.center)
                Text("The picture keeps its shape and fits inside this size.").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Frame rate", selection: $options.frameRate) {
                ForEach(FrameRate.allCases) { Text($0.title).tag($0) }
            }
            Picker("HDR", selection: $options.hdr) {
                ForEach(HDRMode.allCases) { Text($0.title).tag($0) }
            }
            if options.hdr == .keep, options.codec == .h264, sourceIsHDR {
                Text("H.264 can't hold HDR: the video will be converted to SDR. Pick HEVC to keep HDR.").font(.caption).foregroundStyle(.orange)
            }
        }
        if sections.contains(.transform) {
            Picker("Rotate", selection: $options.edits.rotation) {
                ForEach(VideoRotation.allCases) { Text($0.title).tag($0) }
            }
            Toggle("Flip horizontally", isOn: $options.edits.flipHorizontal)
            Toggle("Flip vertically", isOn: $options.edits.flipVertical)
            Picker("Crop", selection: $options.edits.crop) {
                ForEach(CropAspect.allCases) { Text($0.title).tag($0) }
            }
        }
        if sections.contains(.speed) {
            MediaSlider(title: "Speed", value: $options.edits.speed, range: 0.25...4, step: 0.25) { String(format: "%gx", $0) }
            if abs(options.edits.speed - 1) > 0.001, !options.edits.removeAudio {
                Toggle("Keep voice pitch", isOn: $options.edits.keepPitch)
            }
        }
        if sections.contains(.audio) {
            Toggle("Remove sound", isOn: $options.edits.removeAudio)
            if !options.edits.removeAudio {
                Picker("Audio quality", selection: $options.audioKbps) {
                    ForEach([64, 96, 128, 160, 192, 256, 320], id: \.self) { Text("\($0) kbps").tag($0) }
                }
                Toggle("Mono sound", isOn: $options.audioMono)
            }
        }
    }

    static func qualityText(_ q: Double) -> String {
        switch q {
        case ..<0.2: "Smallest"
        case ..<0.4: "Small"
        case ..<0.6: "Balanced"
        case ..<0.8: "High"
        default: "Best"
        }
    }
}

/// "≈ 12 MB · 1280×720 (from 120 MB, −90 %)"
struct VideoEstimateRow: View {
    let info: MediaInfo?
    let options: VideoOptions
    var body: some View {
        if let info, let e = VideoOperation.estimate(info, options: options) {
            let change = info.fileSize > 0 ? Double(e.bytes - info.fileSize) / Double(info.fileSize) * 100 : 0
            VStack(alignment: .leading, spacing: 2) {
                Label("About \(MediaFormat.bytes(e.bytes)) · \(Int(e.size.width))×\(Int(e.size.height))", systemImage: "gauge.with.dots.needle.33percent")
                    .font(.callout.weight(.semibold))
                if info.fileSize > 0 {
                    Text("From \(MediaFormat.bytes(info.fileSize)) (\(change >= 0 ? "+" : "−")\(Int(abs(change).rounded())) %)\(options.edits.speed != 1 || !options.edits.segments.isEmpty ? " for the kept part" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
