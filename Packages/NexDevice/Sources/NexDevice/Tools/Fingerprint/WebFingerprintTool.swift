import SwiftUI
import WebKit
import CryptoKit
import NexCore
import NexUI

/// Device › WebView Fingerprint.
public enum WebFingerprintTool {
    public static let id = "device.web-fingerprint"
    public static let info = ToolInfo(
        id: id, title: "Browser Fingerprint",
        subtitle: "What any website can learn about this device: user agent, screen, languages, canvas and WebGL",
        symbol: "touchid", category: .device,
        keywords: ["fingerprint", "browser", "webview", "user agent", "canvas", "webgl", "privacy", "tracking", "javascript", "navigator"])
    @MainActor public static var descriptor: ToolDescriptor { ToolDescriptor(info) { WebFingerprintView() } }
}

public enum FingerprintScript {
    /// Runs in a blank page and posts one JSON object to the "nex" message handler. No network access.
    public static let html = """
    <!doctype html><html><head><meta name="viewport" content="width=device-width"></head><body><script>
    function h(s){let x=2166136261;for(let i=0;i<s.length;i++){x^=s.charCodeAt(i);x=Math.imul(x,16777619)>>>0}return x.toString(16).padStart(8,'0')}
    function mq(q){try{return matchMedia(q).matches}catch(e){return false}}
    const r={};
    const n=navigator;
    r.userAgent=n.userAgent; r.platform=n.platform; r.vendor=n.vendor;
    r.languages=(n.languages||[]).join(', '); r.cores=n.hardwareConcurrency||0; r.memory=n.deviceMemory||'hidden';
    r.touchPoints=n.maxTouchPoints; r.cookies=n.cookieEnabled; r.doNotTrack=n.doNotTrack||'unset';
    r.screen=screen.width+' × '+screen.height+' @'+devicePixelRatio+'x, '+screen.colorDepth+'-bit';
    r.viewport=innerWidth+' × '+innerHeight;
    const o=Intl.DateTimeFormat().resolvedOptions(); r.timeZone=o.timeZone; r.locale=o.locale;
    r.darkMode=mq('(prefers-color-scheme: dark)'); r.reducedMotion=mq('(prefers-reduced-motion: reduce)');
    r.hdr=mq('(dynamic-range: high)'); r.p3=mq('(color-gamut: p3)'); r.contrast=mq('(prefers-contrast: more)');
    try{const c=document.createElement('canvas');c.width=280;c.height=60;const x=c.getContext('2d');
      x.textBaseline='top';x.font='16px Arial';x.fillStyle='#f60';x.fillRect(100,1,62,20);x.fillStyle='#069';
      x.fillText('NexUtility fingerprint 😀',2,15);x.fillStyle='rgba(102,204,0,0.7)';x.fillText('NexUtility fingerprint 😀',4,17);
      r.canvas=h(c.toDataURL())}catch(e){r.canvas='blocked'}
    try{const g=document.createElement('canvas').getContext('webgl');const d=g.getExtension('WEBGL_debug_renderer_info');
      r.glVendor=d?g.getParameter(d.UNMASKED_VENDOR_WEBGL):g.getParameter(g.VENDOR);
      r.glRenderer=d?g.getParameter(d.UNMASKED_RENDERER_WEBGL):g.getParameter(g.RENDERER);
      r.glVersion=g.getParameter(g.VERSION);
      r.webgl=h([g.getParameter(g.MAX_TEXTURE_SIZE),g.getParameter(g.MAX_RENDERBUFFER_SIZE),(g.getSupportedExtensions()||[]).join()].join('|'))}catch(e){r.webgl='blocked'}
    try{const a=new (window.AudioContext||window.webkitAudioContext)();r.audioRate=a.sampleRate;a.close()}catch(e){r.audioRate='blocked'}
    r.features=[['WebGPU','gpu' in n],['WebAssembly',typeof WebAssembly==='object'],['Service workers','serviceWorker' in n],
      ['IndexedDB','indexedDB' in window],['WebRTC','RTCPeerConnection' in window],['Web Bluetooth','bluetooth' in n],
      ['WebXR','xr' in n],['Payment Request','PaymentRequest' in window],['Web Share','share' in n],
      ['Pointer events','PointerEvent' in window],['Notifications','Notification' in window]]
      .map(f=>f[0]+': '+(f[1]?'yes':'no')).join(', ');
    window.webkit.messageHandlers.nex.postMessage(JSON.stringify(r));
    </script></body></html>
    """

    /// Fields that stay the same between visits; their hash is what a tracker could use as an ID.
    public static let stableKeys = ["userAgent", "platform", "languages", "cores", "screen", "timeZone", "canvas", "glRenderer", "webgl", "audioRate"]

    public static func identifier(_ values: [String: String]) -> String {
        let joined = stableKeys.map { values[$0] ?? "" }.joined(separator: "|")
        return SHA256.hash(data: Data(joined.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static let labels: [(String, String)] = [
        ("userAgent", "User agent"), ("platform", "Platform"), ("vendor", "Vendor"), ("languages", "Languages"),
        ("locale", "Locale"), ("timeZone", "Time zone"), ("cores", "CPU cores"), ("memory", "Device memory"),
        ("touchPoints", "Touch points"), ("screen", "Screen"), ("viewport", "Viewport"), ("darkMode", "Dark mode"),
        ("reducedMotion", "Reduce motion"), ("contrast", "Increased contrast"), ("hdr", "HDR"), ("p3", "Wide color (P3)"),
        ("canvas", "Canvas hash"), ("glVendor", "WebGL vendor"), ("glRenderer", "WebGL renderer"), ("glVersion", "WebGL version"),
        ("webgl", "WebGL hash"), ("audioRate", "Audio sample rate"), ("cookies", "Cookies"), ("doNotTrack", "Do Not Track"),
        ("features", "Features"),
    ]
}

@MainActor
final class FingerprintRunner: NSObject, WKScriptMessageHandler {
    private var webView: WKWebView?
    var onResult: (([String: String]) -> Void)?

    func run() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self, name: "nex")
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        webView = wv
        wv.loadHTMLString(FingerprintScript.html, baseURL: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let s = message.body as? String, let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        var out: [String: String] = [:]
        for (k, v) in obj {
            if let b = v as? Bool { out[k] = b ? "Yes" : "No" } else { out[k] = "\(v)" }
        }
        onResult?(out)
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "nex")
        webView = nil
    }
}

struct WebFingerprintView: View {
    @State private var runner = FingerprintRunner()
    @State private var values: [String: String] = [:]

    var body: some View {
        DevicePage {
            if values.isEmpty {
                ProgressView("Running the test page…").frame(maxWidth: .infinity).padding()
            } else {
                DeviceCard("Fingerprint ID", symbol: "touchid") {
                    Text(FingerprintScript.identifier(values)).font(.title2.monospaced().weight(.semibold)).textSelection(.enabled)
                    Text("A hash of the values that stay the same between visits. Sites can combine them to recognize this device without cookies. iPhones of the same model and settings look almost identical, which is good for privacy.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                DeviceCard("What a website sees", symbol: "safari") {
                    ForEach(FingerprintScript.labels, id: \.0) { key, label in
                        if let v = values[key] { ValueRow(label, v) }
                    }
                }
                Text("Measured in an in-app web view on this device; nothing is sent anywhere. Safari may differ slightly (Advanced Fingerprinting Protection adds noise to canvas and audio).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: FingerprintScript.labels.compactMap { k, l in values[k].map { "\(l): \($0)" } }.joined(separator: "\n")) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .disabled(values.isEmpty)
            }
        }
        .onAppear {
            runner.onResult = { values = $0 }
            if values.isEmpty { runner.run() }
        }
    }
}
