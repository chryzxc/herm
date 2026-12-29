import WebKit

/// Report measured resource sizes, not estimates of CPU or live memory.
struct BrowserTabResources: Equatable {
    let nodes: Int
    let requests: Int
    let bytes: Int
    let idle: Bool

    @MainActor static func inspect(_ web: WKWebView) async -> Self? {
        let script = """
            (() => {
              const list = performance.getEntriesByType('resource');
              const all = document.getElementsByTagName('*');
              const inert = window.__hermSafety?.interactive === false && !window.__hermSafety.executable &&
                document.hidden && document.readyState === 'complete' && all.length < 5000 &&
                !document.querySelector('script,form,input,textarea,select,button,[contenteditable],iframe,frame,object,embed,video,audio,canvas,meta[http-equiv],svg') &&
                !Array.from(all).some(node => node.shadowRoot || node.localName.includes('-') ||
                  node.getAttributeNames().some(name => name.startsWith('on'))) &&
                !document.getAnimations().length && !document.hasFocus();
              return [all.length, list.length, list.reduce((n,r) => n + r.decodedBodySize,0), inert ? 1 : 0];
            })()
            """
        guard let data: [Int] = await BrowserPageSafety.evaluate(script, on: web), data.count == 4 else { return nil }
        return Self(nodes: data[0], requests: data[1], bytes: data[2], idle: data[3] == 1)
    }
}

/// Only evaluate native checks in the isolated client world. Never pull page text, field values or URLs into diagnostics.
@MainActor
enum BrowserPageSafety {
    // Latch risk at document start, even if a form or script is removed before the user inspects the tab.
    static let monitor = """
        (() => {
          const risks = 'form,input,textarea,select,[contenteditable],iframe,frame,object,embed,[role=textbox]';
          const state = window.__hermSafety = { interactive: false, executable: false };
          const protect = () => { state.interactive = true; observer.disconnect(); };
          const observer = new MutationObserver(records => {
            for (const record of records) for (const node of record.addedNodes) {
              if (node.nodeType !== 1) continue;
              if (node.matches(risks) || node.querySelector(risks)) return protect();
              if (node.matches('script') || node.querySelector('script')) state.executable = true;
            }
          });
          observer.observe(document, { childList: true, subtree: true });
          for (const event of ['input','submit','drop','beforeinput','pagehide']) addEventListener(event, protect, true);
        })();
        """

    static func permitsCapture(_ web: WKWebView) async -> Bool {
        guard !web.isLoading, BrowserCapturePolicy.allows(web.url), web.window?.isVisible == true,
            !web.isHiddenOrHasHiddenAncestor
        else { return false }
        let script = """
            (() => {
              const unsafe = 'form,input,textarea,select,[contenteditable],iframe,frame,object,embed,video,canvas,[role=textbox]';
              return window.__hermSafety?.interactive === false && document.readyState === 'complete'
                && !document.hidden && !document.querySelector(unsafe)
                && !/sign[ -]?in|log[ -]?in|pass(word|key)|verification code|authenticate/i.test(document.title)
                && !Array.from(document.querySelectorAll('*')).some(node => node.shadowRoot);
            })()
            """
        let safe: Bool? = await evaluate(script, on: web)
        return safe == true && !Task.isCancelled
    }

    static func frame(_ web: WKWebView) async -> CGImage? {
        let size = web.bounds.size
        guard min(size.width, size.height) > 1, await permitsCapture(web) else { return nil }
        let config = WKSnapshotConfiguration()
        let limit = 639 / max(1, web.window?.backingScaleFactor ?? 2)
        config.snapshotWidth = NSNumber(value: size.width * min(1, limit / max(size.width, size.height)))
        let image = try? await web.takeSnapshot(configuration: config)
        guard await permitsCapture(web) else { return nil }
        return image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func evaluate<Value: Sendable>(_ script: String, on web: WKWebView) async -> Value? {
        await withCheckedContinuation { continuation in
            web.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                continuation.resume(returning: (try? result.get()) as? Value)
            }
        }
    }
}
