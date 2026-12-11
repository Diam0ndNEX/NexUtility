import SwiftUI
import CoreNFC
import UIKit
import NexCore
import NexUI

/// Device › NFC Reader.
public enum NFCReaderTool {
    public static let id = "device.nfc"
    public static let info = ToolInfo(
        id: id, title: "NFC Reader",
        subtitle: "Reads NFC tags and shows their links, text, capacity and lock state",
        symbol: "wave.3.right", category: .device,
        keywords: ["nfc", "ndef", "tag", "sticker", "rfid", "ntag", "contactless", "reader", "amiibo"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { NFCReaderView() } }
}

/// One decoded NDEF record.
public struct NFCRecordInfo: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public var kind: String
    public var value: String
    public static func == (a: NFCRecordInfo, b: NFCRecordInfo) -> Bool { a.kind == b.kind && a.value == b.value }
}

public struct NFCReadResult: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public var date = Date()
    public var status: String
    public var capacity: Int
    public var records: [NFCRecordInfo]
    public static func == (a: NFCReadResult, b: NFCReadResult) -> Bool { a.id == b.id }
}

public enum NDEFDecode {
    /// NDEF URI prefix table (NFC Forum URI RTD).
    static let uriPrefixes = ["", "http://www.", "https://www.", "http://", "https://", "tel:", "mailto:",
                              "ftp://anonymous:anonymous@", "ftp://ftp.", "ftps://", "sftp://", "smb://", "nfs://",
                              "ftp://", "dav://", "news:", "telnet://", "imap:", "rtsp://", "urn:", "pop:", "sip:",
                              "sips:", "tftp:", "btspp://", "btl2cap://", "btgoep://", "tcpobex://", "irdaobex://",
                              "file://", "urn:epc:id:", "urn:epc:tag:", "urn:epc:pat:", "urn:epc:raw:", "urn:epc:",
                              "urn:nfc:"]

    /// Decodes a well-known URI payload (prefix byte + rest).
    public static func uri(_ payload: Data) -> String? {
        guard let first = payload.first else { return nil }
        let prefix = Int(first) < uriPrefixes.count ? uriPrefixes[Int(first)] : ""
        return prefix + String(decoding: payload.dropFirst(), as: UTF8.self)
    }

    /// Decodes a well-known Text payload (status byte, language code, text).
    public static func text(_ payload: Data) -> (language: String, text: String)? {
        guard let status = payload.first else { return nil }
        let langLength = Int(status & 0x3F)
        guard payload.count >= 1 + langLength else { return nil }
        let lang = String(decoding: payload.dropFirst().prefix(langLength), as: UTF8.self)
        let body = payload.dropFirst(1 + langLength)
        let utf16 = status & 0x80 != 0
        let text = utf16 ? (String(data: Data(body), encoding: .utf16) ?? "") : String(decoding: body, as: UTF8.self)
        return (lang, text)
    }
}

@MainActor
@Observable
final class NFCReader: NSObject, NFCNDEFReaderSessionDelegate {
    var results: [NFCReadResult] = []
    var error: String?
    @ObservationIgnored private var session: NFCNDEFReaderSession?

    /// The main app only carries the NFC entitlement once Capability Check proves Flarestore keeps it.
    static var entitled: Bool { !Entitlements.strings("com.apple.developer.nfc.readersession.formats").isEmpty }
    static var hardware: Bool { NFCNDEFReaderSession.readingAvailable }

    func scan() {
        error = nil
        let s = NFCNDEFReaderSession(delegate: self, queue: nil, invalidateAfterFirstRead: false)
        s.alertMessage = "Hold the top of your iPhone near the tag."
        s.begin()
        session = s
    }

    nonisolated func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
        let code = (error as? NFCReaderError)?.code
        let text = error.localizedDescription
        Task { @MainActor in
            if code != .readerSessionInvalidationErrorUserCanceled && code != .readerSessionInvalidationErrorFirstNDEFTagRead {
                self.error = text
            }
            self.session = nil
        }
    }

    nonisolated func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {}

    nonisolated func readerSession(_ session: NFCNDEFReaderSession, didDetect tags: [NFCNDEFTag]) {
        guard let tag = tags.first else { return }
        session.connect(to: tag) { error in
            if let error { session.invalidate(errorMessage: error.localizedDescription); return }
            tag.queryNDEFStatus { status, capacity, error in
                let statusText: String = switch status {
                case .notSupported: "Not NDEF formatted"
                case .readOnly: "Read-only (locked)"
                case .readWrite: "Writable"
                @unknown default: "Unknown"
                }
                guard status != .notSupported else {
                    Self.deliver(NFCReadResult(status: statusText, capacity: capacity, records: []), from: self)
                    session.alertMessage = "Tag found, but it holds no NDEF data."
                    session.invalidate()
                    return
                }
                tag.readNDEF { message, _ in
                    let records = (message?.records ?? []).map(Self.describe)
                    Self.deliver(NFCReadResult(status: statusText, capacity: capacity, records: records), from: self)
                    session.alertMessage = "Read \(records.count) record\(records.count == 1 ? "" : "s")."
                    session.invalidate()
                }
            }
        }
    }

    nonisolated private static func deliver(_ r: NFCReadResult, from reader: NFCReader) {
        Task { @MainActor in reader.results.insert(r, at: 0) }
    }

    nonisolated private static func describe(_ p: NFCNDEFPayload) -> NFCRecordInfo {
        let type = String(decoding: p.type, as: UTF8.self)
        switch p.typeNameFormat {
        case .nfcWellKnown where type == "U":
            return NFCRecordInfo(kind: "Link", value: NDEFDecode.uri(p.payload) ?? "")
        case .nfcWellKnown where type == "T":
            let t = NDEFDecode.text(p.payload)
            return NFCRecordInfo(kind: "Text (\(t?.language ?? "?"))", value: t?.text ?? "")
        case .media:
            let body = String(data: p.payload, encoding: .utf8) ?? "\(p.payload.count) bytes"
            return NFCRecordInfo(kind: type, value: body)
        case .absoluteURI:
            return NFCRecordInfo(kind: "Link", value: String(decoding: p.payload, as: UTF8.self))
        case .empty:
            return NFCRecordInfo(kind: "Empty", value: "")
        default:
            return NFCRecordInfo(kind: type.isEmpty ? "Data" : type, value: p.payload.map { String(format: "%02X", $0) }.joined(separator: " "))
        }
    }
}

struct NFCReaderView: View {
    @State private var reader = NFCReader()

    var body: some View {
        DevicePage {
            if !NFCReader.hardware && DeviceCatalog.isSimulator {
                UnavailableNote(title: "No NFC here", reason: "The Simulator has no NFC reader. Run this on iPhone.", symbol: "wave.3.right")
            } else if UIDevice.current.userInterfaceIdiom == .pad {
                UnavailableNote(title: "iPad has no NFC reader", reason: "Apple doesn't let apps read NFC on iPad. Use the iPhone.", symbol: "wave.3.right")
            } else if !NFCReader.entitled {
                UnavailableNote(title: "NFC needs a signing capability",
                                reason: "Reading tags needs the NFC entitlement in the signing profile. NexUtility turns this on once Settings › Capability Check shows Flarestore keeps it; until then iOS blocks NFC for this app.",
                                symbol: "signature")
            } else {
                Button { reader.scan() } label: {
                    Label("Scan a Tag", systemImage: "wave.3.right").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            }
            ForEach(reader.results) { r in
                DeviceCard("Tag", symbol: "tag", trailing: r.date.formatted(date: .omitted, time: .standard)) {
                    InfoLine("State", r.status)
                    if r.capacity > 0 { InfoLine("Capacity", "\(r.capacity) bytes") }
                    if r.records.isEmpty { Text("No records").foregroundStyle(.secondary) }
                    ForEach(r.records) { rec in ValueRow(rec.kind, rec.value) }
                }
            }
            if let e = reader.error { ErrorText(e) }
        }
        .verdictBar(NFCReaderTool.id)
    }
}
