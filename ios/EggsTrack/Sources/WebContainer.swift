import SwiftUI
import WebKit
import UIKit

/// Hosts the bundled Eggs Track page (incubation-tracker.html, shared with the PWA)
/// and bridges the bits a plain web view can't do natively.
struct WebContainer: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> EggsWebViewController { EggsWebViewController() }
    func updateUIViewController(_ vc: EggsWebViewController, context: Context) {}
}

final class EggsWebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler, UIScrollViewDelegate {
    private var webView: WKWebView!

    /// Runs after the page script: routes file downloads and sharing to the iOS share sheet,
    /// and adds light haptics to taps on buttons.
    private static let bridgeJS = """
    (function(){
      var post=function(m){ window.webkit.messageHandlers.native.postMessage(m); };
      window.download=function(text,mime,fn){ post({type:'file',text:String(text),name:fn||'export.txt'}); };
      window.exportData=function(){
        var out=window.exportPayload?exportPayload():{v:1,exportedAt:new Date().toISOString(),eggs:eggs,incubators:incubators};
        post({type:'file',text:JSON.stringify(out,null,2),name:'eggs-track-'+today()+'.json'});
      };
      // Keep the status bar + native alerts in step with the in-app Appearance setting
      var sendTheme=function(){ post({type:'theme',dark:document.documentElement.getAttribute('data-theme')==='dark',mode:localStorage.getItem('drydown.theme')||'system'}); };
      if(window.applyTheme){ var _at=window.applyTheme; window.applyTheme=function(){ _at(); sendTheme(); }; }
      sendTheme();
      try{ navigator.share=function(d){ post({type:'share',text:(d&&(d.text||d.url))||''}); return Promise.resolve(); }; }catch(e){}
      document.addEventListener('click',function(ev){
        var b=ev.target.closest&&ev.target.closest('button,.sumcard,.egg,.cell');
        if(!b) return;
        var heavy=b.matches('.savebtn,.delbtn,.cbtn.heat,.btn');
        post({type:'haptic',style:heavy?'medium':'light'});
      },true);
    })();
    """

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()          // persistent localStorage = the user's eggs
        config.allowsInlineMediaPlayback = true
        let ucc = WKUserContentController()
        ucc.add(WeakHandler(self), name: "native")
        let info = Bundle.main.infoDictionary ?? [:]
        let ver = "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))"
        ucc.addUserScript(WKUserScript(source: "window.APP_VERSION='\(ver)';window.IS_NATIVE_APP=true;", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        ucc.addUserScript(WKUserScript(source: Self.bridgeJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        #if DEBUG
        ucc.addUserScript(WKUserScript(source: "window.__errs=[];window.addEventListener('error',function(e){window.__errs.push(e.message+' @'+e.lineno)});", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        #endif
        config.userContentController = ucc

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .systemGroupedBackground
        webView.scrollView.backgroundColor = .systemGroupedBackground
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.allowsLinkPreview = false
        // Behave like an app, not a web page: no pinch / double-tap zoom, no back-forward swipes,
        // no page-level scroll indicators (each screen scrolls itself).
        webView.allowsBackForwardNavigationGestures = false
        webView.scrollView.delegate = self
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        webView.scrollView.minimumZoomScale = 1
        webView.scrollView.maximumZoomScale = 1
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        if #available(iOS 16.0, *) { webView.isFindInteractionEnabled = false }
        #if DEBUG
        if #available(iOS 16.4, *) { webView.isInspectable = true }
        #endif
        view = webView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard let url = Bundle.main.url(forResource: "incubation-tracker", withExtension: "html") else { return }
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    // WKWebView can report env(safe-area-inset-*) as 0 on the first screen after launch,
    // so hand the real insets to the page as CSS variables (--sat / --sab).
    private var sentInsets: UIEdgeInsets?
    private func pushSafeArea(force: Bool = false) {
        guard let wv = webView else { return }
        let i = view.window?.safeAreaInsets ?? view.safeAreaInsets
        if !force && i == sentInsets { return }
        sentInsets = i
        wv.evaluateJavaScript("document.documentElement.style.setProperty('--sat','\(i.top)px');document.documentElement.style.setProperty('--sab','\(i.bottom)px');", completionHandler: nil)
    }
    override func viewSafeAreaInsetsDidChange() { super.viewSafeAreaInsetsDidChange(); pushSafeArea() }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); pushSafeArea() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pushSafeArea(force: true)
        #if DEBUG
        // Screenshot automation (simulator only): `simctl launch … -demoFile /path/demo.js`
        // runs that script after each page load (it seeds sample data and opens a screen).
        if let path = UserDefaults.standard.string(forKey: "demoFile"),
           let js = try? String(contentsOfFile: path, encoding: .utf8) {
            webView.evaluateJavaScript(js, completionHandler: nil)
        }
        webView.evaluateJavaScript("document.title+'|'+document.querySelectorAll('.egg,.empty').length+'|'+(window.__errs||[]).join(' ;; ')") { r, e in
            NSLog("EGGSDBG %@ %@", String(describing: r), String(describing: e))
        }
        #endif
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { NSLog("EGGSDBG fail %@", error.localizedDescription) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { NSLog("EGGSDBG failprov %@", error.localizedDescription) }

    // MARK: No zooming
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { nil }

    // MARK: No web long-press menus (Open / Copy Link / Save Image …)
    func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                 completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
        completionHandler(nil)
    }

    // MARK: Links — anything that isn't the bundled page opens in Safari
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = action.request.url, url.scheme != "file", url.scheme != "about", url.scheme != "blob" {
            UIApplication.shared.open(url)
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { UIApplication.shared.open(url) }   // target=_blank
        return nil
    }

    // MARK: JS alert / confirm / prompt as native alerts (WKWebView shows nothing otherwise)
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        presentSafely(a, fallback: completionHandler)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let ar = isArabic
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: ar ? "إلغاء" : "Cancel", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: ar ? "حذف" : "Delete", style: .destructive) { _ in completionHandler(true) })
        presentSafely(a) { completionHandler(false) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let ar = isArabic
        let a = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        a.addTextField { tf in tf.text = defaultText; tf.keyboardType = .numberPad }
        a.addAction(UIAlertAction(title: ar ? "إلغاء" : "Cancel", style: .cancel) { _ in completionHandler(nil) })
        a.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(a.textFields?.first?.text) })
        presentSafely(a) { completionHandler(nil) }
    }

    private var isArabic: Bool { UserDefaults.standard.string(forKey: "lastLang") == "ar" }

    private func presentSafely(_ vc: UIViewController, fallback: @escaping () -> Void) {
        guard presentedViewController == nil else { fallback(); return }
        present(vc, animated: true)
    }

    // MARK: Bridge messages
    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "file":
            let name = (body["name"] as? String ?? "export.txt").replacingOccurrences(of: "/", with: "-")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try? (body["text"] as? String ?? "").write(to: url, atomically: true, encoding: .utf8)
            share([url])
        case "share":
            share([body["text"] as? String ?? ""])
        case "haptic":
            let style: UIImpactFeedbackGenerator.FeedbackStyle = (body["style"] as? String) == "medium" ? .medium : .light
            UIImpactFeedbackGenerator(style: style).impactOccurred()
        case "theme":
            let mode = body["mode"] as? String ?? "system"
            let style: UIUserInterfaceStyle = mode == "dark" ? .dark : (mode == "light" ? .light : .unspecified)
            view.window?.overrideUserInterfaceStyle = style
            return
        default: break
        }
        // remember the UI language for native alert buttons
        webView.evaluateJavaScript("typeof lang!=='undefined'?lang:'en'") { r, _ in
            if let l = r as? String { UserDefaults.standard.set(l, forKey: "lastLang") }
        }
    }

    private func share(_ items: [Any]) {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = view
        vc.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 80, width: 1, height: 1)
        present(vc, animated: true)
    }
}

/// Avoids the retain cycle WKUserContentController creates with its handlers.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}
