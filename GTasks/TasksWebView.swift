import SwiftUI
import WebKit

// MARK: - WebViewModel

class WebViewModel: ObservableObject {
    var webView: WKWebView?
    @Published var zoomLevel: CGFloat
    var onBadgeUpdate: ((Int, Int, [String]) -> Void)?

    private var scanTimer: Timer?

    let tasksURL = URL(string: "https://tasks.google.com/embed/?origin=https://calendar.google.com&fullWidth=1")!

    init() {
        let stored = UserDefaults.standard.double(forKey: "zoomLevel")
        zoomLevel = stored > 0 ? CGFloat(stored) : 1.0
    }

    func reload() {
        webView?.load(URLRequest(url: tasksURL))
    }

    func zoomIn() {
        zoomLevel = min(2.0, zoomLevel + 0.05)
        applyZoom()
    }

    func zoomOut() {
        zoomLevel = max(0.5, zoomLevel - 0.05)
        applyZoom()
    }

    func resetZoom() {
        zoomLevel = 1.0
        applyZoom()
    }

    func applyZoom() {
        webView?.pageZoom = zoomLevel
        UserDefaults.standard.set(Double(zoomLevel), forKey: "zoomLevel")
    }

    func applyLayoutFix() {
        let js = """
        (function() {
            var id = 'gtasks-layout';
            if (document.getElementById(id)) return;
            var style = document.createElement('style');
            style.id = id;
            style.textContent = `
                html, body {
                    width: 100% !important;
                    margin: 0 !important;
                    padding: 0 !important;
                }
                div, section, main, c-wiz,
                [role="main"], [role="list"],
                [role="listitem"], [role="navigation"] {
                    max-width: none !important;
                }
            `;
            document.head.appendChild(style);
        })();
        """
        webView?.evaluateJavaScript(js)
    }

    func applyDarkMode() {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        let js = """
        (function() {
            var id = 'gtasks-dark-mode';
            var existing = document.getElementById(id);
            if (existing) existing.remove();
            if (!\(isDark)) return;
            var style = document.createElement('style');
            style.id = id;
            style.textContent = `
                html {
                    filter: invert(1.0) hue-rotate(180deg) !important;
                    background-color: #000 !important;
                }
                img, video, canvas, svg, picture,
                [style*="background-image"],
                .google-material-icons,
                i.material-icons,
                .material-icons-extended {
                    filter: invert(1.0) hue-rotate(180deg) !important;
                }
            `;
            document.head.appendChild(style);
        })();
        """

        webView?.evaluateJavaScript(js)
    }

    // MARK: - Overdue Task Scanner

    func startPeriodicScan() {
        scanTimer?.invalidate()
        // Scan every 60 seconds
        scanTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.scanForOverdueTasks()
        }
        // First scan after a short delay (let page render fully)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.scanForOverdueTasks()
        }
    }

    func scanForOverdueTasks() {
        let js = """
        (function() {
            var overdueNames = [];
            var todayCount = 0;
            var seen = new Set();

            // Scan all span elements for overdue indicators
            document.querySelectorAll('span, div').forEach(function(el) {
                var text = el.textContent.trim();
                // Skip empty, long text, or container elements
                if (!text || text.length > 40 || el.children.length > 3) return;

                // Check for red text color (Google uses red for overdue dates)
                var color = window.getComputedStyle(el).color;
                var m = color.match(/(\\d+)/g);
                if (m) {
                    var r = parseInt(m[0]), g = parseInt(m[1]), b = parseInt(m[2]);
                    // Red-ish: high red, low green, low blue
                    if (r > 180 && g < 100 && b < 100) {
                        // Find the parent task's name
                        var item = el.closest('[role="listitem"]');
                        if (!item) item = el.parentElement && el.parentElement.parentElement;
                        if (item) {
                            // First direct text span is usually the task name
                            var nameEl = item.querySelector('span');
                            var name = nameEl ? nameEl.textContent.trim() : '';
                            if (name && name.length < 80 && !seen.has(name)) {
                                seen.add(name);
                                overdueNames.push(name);
                            }
                        }
                    }
                }

                // Count tasks due today
                if (text === 'Today' && el.closest('[role="listitem"]')) {
                    todayCount++;
                }
            });

            window.webkit.messageHandlers.taskBadge.postMessage({
                overdue: overdueNames.length,
                today: todayCount,
                names: overdueNames
            });
        })();
        """
        webView?.evaluateJavaScript(js)
    }
}

// MARK: - Weak Script Message Handler (avoids retain cycle)

class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(_ delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(controller, didReceive: message)
    }
}

// MARK: - TasksWebView

struct TasksWebView: NSViewRepresentable {
    @ObservedObject var viewModel: WebViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(viewModel: viewModel)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.userContentController.add(
            WeakScriptMessageHandler(context.coordinator),
            name: "taskBadge"
        )

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"
        wv.navigationDelegate = context.coordinator
        wv.autoresizingMask = [.width, .height]
        wv.load(URLRequest(url: viewModel.tasksURL))
        wv.pageZoom = viewModel.zoomLevel

        DispatchQueue.main.async { viewModel.webView = wv }
        return wv
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    // MARK: - Coordinator

    class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let viewModel: WebViewModel

        init(viewModel: WebViewModel) {
            self.viewModel = viewModel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            viewModel.applyLayoutFix()
            viewModel.applyDarkMode()
            viewModel.applyZoom()
            viewModel.startPeriodicScan()
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "taskBadge",
                  let body = message.body as? [String: Any] else { return }

            let overdue = body["overdue"] as? Int ?? 0
            let today = body["today"] as? Int ?? 0
            let names = body["names"] as? [String] ?? []

            viewModel.onBadgeUpdate?(overdue, today, names)
        }
    }
}
