// 넘버스 교과서 메이커(가제) — Mac 창. 화면은 web/ 폴더, 일은 Engine이 합니다.
import AppKit
import WebKit

/// 넣을 수 있는 파일(PDF·그림·슬라이드·문서)이나 폴더인지
func acceptable(_ u: URL) -> Bool {
    var isDir: ObjCBool = false
    if FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue, Importer.kind(of: u) == nil { return true }
    return Importer.kind(of: u) != nil || ["hwp", "hwpx"].contains(u.pathExtension.lowercased())
}

/// 파일을 창에 끌어다 놓으면 경로를 화면에 넘깁니다(웹 화면은 파일 경로를 알 수 없어서).
final class DropWebView: WKWebView {
    var onPDFs: (([URL]) -> Void)?

    private func pdfs(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter(acceptable)
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingEntered(sender)
        return pdfs(sender).isEmpty ? op : .copy
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingUpdated(sender)
        return pdfs(sender).isEmpty ? op : .copy
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let found = pdfs(sender)
        if found.isEmpty { return super.performDragOperation(sender) }
        onPDFs?(found)
        return true
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate {
    var window: NSWindow!
    var web: DropWebView!
    var server: LocalServer!
    var api: AppAPI!
    var pending: [URL] = []
    var loaded = false
    let printURL = CommandLine.arguments.contains("--print-url")

    var appName: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "넘버스 교과서 메이커" }
    var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }

    func applicationDidFinishLaunching(_ n: Notification) {
        var webRoot = Bundle.main.resourceURL!.appendingPathComponent("web")
        if let i = CommandLine.arguments.firstIndex(of: "--web"), i + 1 < CommandLine.arguments.count {
            webRoot = URL(fileURLWithPath: CommandLine.arguments[i + 1])  // 개발할 때 원본 폴더를 바로 씁니다.
        }
        api = AppAPI(webRoot: webRoot, appName: appName, appVersion: appVersion)
        do {
            server = try LocalServer { [weak self] r in self?.api.handle(r) ?? .error("준비 중입니다.", status: 500) }
        } catch {
            let a = NSAlert()
            a.messageText = "화면을 열지 못했습니다."
            a.informativeText = "\(error)"
            a.runModal()
            NSApp.terminate(nil)
            return
        }
        let url = "\(server.baseURL)/?t=\(server.token)"
        if printURL { print(url); fflush(stdout) }
        buildMenu()

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        web = DropWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        web.onPDFs = { [weak self] urls in self?.deliver(urls) }

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = appName
        window.minSize = NSSize(width: 1100, height: 720)
        window.backgroundColor = NSColor(srgbRed: 1, green: 0.992, blue: 0.961, alpha: 1)
        window.contentView = web
        window.setFrameAutosaveName("ntb.main")
        if !window.setFrameUsingName("ntb.main") { window.center() }
        window.makeKeyAndOrderFront(nil)
        web.load(URLRequest(url: URL(string: url)!))
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard api?.runner.isRunning == true else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "Numbers 파일을 만드는 중입니다."
        a.informativeText = "지금 끝내면 만들던 문서는 저장하지 않고 닫습니다."
        a.addButton(withTitle: "계속 만들기")
        a.addButton(withTitle: "멈추고 끝내기")
        if a.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        api.runner.cancel()
        return .terminateNow
    }

    /// Dock 아이콘에 파일을 놓거나 "다음으로 열기"를 했을 때
    func application(_ application: NSApplication, open urls: [URL]) {
        deliver(urls.filter(acceptable))
    }

    func applicationWillTerminate(_ n: Notification) { api?.cleanup() }

    func deliver(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard loaded, let web = web else { pending += urls; return }
        let paths = urls.map(\.path)
        guard let d = try? JSONSerialization.data(withJSONObject: paths), let js = String(data: d, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.ntbDrop && window.ntbDrop(\(js))")
        NSApp.activate(ignoringOtherApps: true)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded = true
        let p = pending
        pending = []
        deliver(p)
    }

    /// 화면 밖 주소로 가지 않게 합니다(만든 파일·링크는 API로 엽니다).
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let u = action.request.url
        if u?.host == "127.0.0.1" && u?.port.map({ UInt16($0) }) == server.port { decisionHandler(.allow); return }
        if let u = u, ["http", "https"].contains(u.scheme ?? ""), action.navigationType == .linkActivated { NSWorkspace.shared.open(u) }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert()
        a.messageText = message
        a.addButton(withTitle: "확인")
        a.addButton(withTitle: "취소")
        completionHandler(a.runModal() == .alertFirstButtonReturn)
    }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "\(appName) 정보", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "\(appName) 가리기", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "\(appName) 끝내기", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let fileItem = NSMenuItem()
        main.addItem(fileItem)
        let fileMenu = NSMenu(title: "파일")
        fileMenu.addItem(withTitle: "파일 넣기…", action: #selector(openPDF), keyEquivalent: "o")
        fileMenu.addItem(withTitle: "창 닫기", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu

        // 편집 메뉴가 있어야 입력칸에서 ⌘C·⌘V·⌘Z가 됩니다.
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "편집")
        edit.addItem(withTitle: "실행 취소", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "실행 복귀", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "오려두기", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "복사하기", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "붙이기", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "모두 선택", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit

        let winItem = NSMenuItem()
        main.addItem(winItem)
        let win = NSMenu(title: "윈도우")
        win.addItem(withTitle: "최소화", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "확대/축소", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        winItem.submenu = win
        NSApp.windowsMenu = win
        NSApp.mainMenu = main
    }

    @objc func openPDF() {
        web?.evaluateJavaScript("window.ntbPick && window.ntbPick()")
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
