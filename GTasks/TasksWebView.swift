import SwiftUI
import WebKit

// MARK: - WebViewModel

class WebViewModel: ObservableObject {
    var webView: WKWebView?
    @Published var zoomLevel: CGFloat
    var onBadgeUpdate: ((Int, [String]) -> Void)?
    var onRemindersFound: (([ReminderInfo]) -> Void)?

    private var scanTimer: Timer?
    private var reminderTimer: Timer?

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

    // MARK: - DOM-based Overdue Scanner (fallback when API not signed in)

    func startPeriodicScan() {
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.scanForOverdueTasks()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.scanForOverdueTasks()
        }
    }

    func stopPeriodicScan() {
        scanTimer?.invalidate()
        scanTimer = nil
    }

    func scanForOverdueTasks() {
        let js = """
        (function() {
            var overdueNames = [];
            var seen = new Set();

            document.querySelectorAll('span').forEach(function(span) {
                var text = span.textContent.trim();
                if (!text || text.length > 40 || text.length < 1) return;
                if (span.children.length > 2) return;
                if (text.includes('\\n')) return;

                var style = window.getComputedStyle(span);
                var color = style.color;
                var bgColor = style.backgroundColor;
                var m = color.match(/(\\d+)/g);
                if (!m) return;
                var r = parseInt(m[0]), g = parseInt(m[1]), b = parseInt(m[2]);

                var isRedish = (r > 150 && g < 130 && b < 130 && (r - g) > 50);

                var bgM = bgColor.match(/(\\d+)/g);
                var isRedBg = false;
                if (bgM) {
                    var br = parseInt(bgM[0]), bg = parseInt(bgM[1]), bb = parseInt(bgM[2]);
                    isRedBg = (br > 150 && bg < 130 && bb < 130 && (br - bg) > 50);
                }

                var isOverdueText = /^(Overdue|Past due|Yesterday)$/i.test(text);
                var isOverdue = isRedish || isRedBg || isOverdueText;

                if (isOverdue) {
                    var item = span.closest('[role="listitem"]')
                             || span.closest('[data-taskid]')
                             || span.closest('li');
                    if (item) {
                        var allSpans = item.querySelectorAll('span');
                        for (var i = 0; i < allSpans.length; i++) {
                            var name = allSpans[i].textContent.trim();
                            if (name.length > 2 && name.length < 80
                                && name !== text && !name.includes('\\n')
                                && !seen.has(name)
                                && allSpans[i].children.length === 0) {
                                seen.add(name);
                                overdueNames.push(name);
                                break;
                            }
                        }
                    }
                }
            });

            window.webkit.messageHandlers.taskBadge.postMessage({
                overdue: overdueNames.length,
                names: overdueNames
            });
        })();
        """
        webView?.evaluateJavaScript(js)
    }

    // MARK: - DOM-based Reminder Time Scanner

    func startReminderScan() {
        reminderTimer?.invalidate()
        reminderTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.scanForReminderTimes()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.scanForReminderTimes()
        }
    }

    func stopReminderScan() {
        reminderTimer?.invalidate()
        reminderTimer = nil
    }

    func scanForReminderTimes() {
        let js = """
        (function() {
            var results = [];
            var timePattern = /\\d{1,2}:\\d{2}\\s*(AM|PM)/i;
            var allSpans = document.querySelectorAll('span');
            var seen = new Set();

            allSpans.forEach(function(span) {
                var t = span.textContent.trim();
                if (!t || t.length > 60 || t.length < 5) return;
                if (t.includes('\\n')) return;

                var cleanTime = t.match(/^(Today|Tomorrow|Mon|Tue|Wed|Thu|Fri|Sat|Sun|Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[^\\d]*\\d{1,2}:\\d{2}\\s*(AM|PM)$/i);
                if (!cleanTime) return;

                // Walk up to find the full task item container (20+ spans)
                var taskRow = null;
                var el = span.parentElement;
                for (var up = 0; up < 30 && el; up++) {
                    var role = el.getAttribute ? el.getAttribute('role') : '';
                    if (role === 'listitem') { taskRow = el; break; }
                    var sc = el.querySelectorAll ? el.querySelectorAll('span').length : 0;
                    if (sc >= 20) { taskRow = el; break; }
                    el = el.parentElement;
                }
                if (!taskRow) return;

                // Find task name: first substantial span that is not time/UI text
                var nameSpans = taskRow.querySelectorAll('span');
                var taskName = '';
                var uiLabels = /^(Date|time|Today|Tomorrow|Yesterday|Details|Repeat|Add deadline|Add a subtask|Delete|Starred|Date \\/ time|Task options|Mark as completed|Star)$/i;
                for (var i = 0; i < nameSpans.length; i++) {
                    var name = nameSpans[i].textContent.trim();
                    if (name.length > 2 && name.length < 80
                        && name !== t
                        && !timePattern.test(name)
                        && !uiLabels.test(name)
                        && !name.includes('\\n')
                        && !name.includes('Date / time')
                        && !name.includes('AMDate')
                        && !name.includes('PMDate')) {
                        taskName = name;
                        break;
                    }
                }

                if (taskName && !seen.has(taskName + t)) {
                    seen.add(taskName + t);
                    results.push({ name: taskName, time: t });
                }
            });

            window.webkit.messageHandlers.taskBadge.postMessage({
                type: 'reminders',
                reminders: results
            });
        })();
        """
        webView?.evaluateJavaScript(js)
    }
}

// MARK: - ReminderInfo

struct ReminderInfo: Equatable {
    let taskName: String
    let fireDate: Date

    static func parse(name: String, timeText: String) -> ReminderInfo? {
        let now = Date()
        let calendar = Calendar.current

        let timePart = extractTime(from: timeText)
        guard let timePart = timePart else { return nil }

        var dateComponent: Date?

        if timeText.hasPrefix("Today") {
            dateComponent = calendar.startOfDay(for: now)
        } else if timeText.hasPrefix("Tomorrow") {
            dateComponent = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        } else {
            let dateFormatter = DateFormatter()
            dateFormatter.locale = Locale(identifier: "en_US_POSIX")

            let weekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
            let firstWord = String(timeText.prefix(3))
            if weekdays.contains(firstWord) {
                let weekdayMap = ["Sun": 1, "Mon": 2, "Tue": 3, "Wed": 4, "Thu": 5, "Fri": 6, "Sat": 7]
                if let targetDay = weekdayMap[firstWord] {
                    let todayWeekday = calendar.component(.weekday, from: now)
                    var daysAhead = targetDay - todayWeekday
                    if daysAhead <= 0 { daysAhead += 7 }
                    dateComponent = calendar.date(byAdding: .day, value: daysAhead, to: calendar.startOfDay(for: now))
                }
            }

            if dateComponent == nil {
                let patterns = ["MMM d, yyyy", "MMM d"]
                for pattern in patterns {
                    dateFormatter.dateFormat = pattern
                    let parts = timeText.components(separatedBy: ",")
                    let dateString: String
                    if parts.count >= 2 {
                        dateString = parts.dropLast().joined(separator: ",").trimmingCharacters(in: .whitespaces)
                    } else {
                        continue
                    }
                    if let parsed = dateFormatter.date(from: dateString) {
                        if pattern == "MMM d" {
                            var comps = calendar.dateComponents([.month, .day], from: parsed)
                            comps.year = calendar.component(.year, from: now)
                            dateComponent = calendar.date(from: comps)
                        } else {
                            dateComponent = parsed
                        }
                        break
                    }
                }
            }
        }

        guard let baseDate = dateComponent else { return nil }

        let fireDate = calendar.date(bySettingHour: timePart.hour, minute: timePart.minute, second: 0, of: baseDate)
        guard let fireDate = fireDate else { return nil }

        return ReminderInfo(taskName: name, fireDate: fireDate)
    }

    private static func extractTime(from text: String) -> (hour: Int, minute: Int)? {
        let pattern = #"(\d{1,2}):(\d{2})\s*(AM|PM)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }

        guard let hourRange = Range(match.range(at: 1), in: text),
              let minRange = Range(match.range(at: 2), in: text),
              let periodRange = Range(match.range(at: 3), in: text) else { return nil }

        var hour = Int(text[hourRange]) ?? 0
        let minute = Int(text[minRange]) ?? 0
        let period = String(text[periodRange]).uppercased()

        if period == "PM" && hour != 12 { hour += 12 }
        if period == "AM" && hour == 12 { hour = 0 }

        return (hour: hour, minute: minute)
    }
}

// MARK: - Weak Script Message Handler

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
            if !GoogleTasksAPI.shared.isSignedIn {
                viewModel.startPeriodicScan()
            }
            viewModel.startReminderScan()
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "taskBadge",
                  let body = message.body as? [String: Any] else { return }

            if let type = body["type"] as? String, type == "reminders",
               let reminders = body["reminders"] as? [[String: String]] {
                var parsed: [ReminderInfo] = []
                for r in reminders {
                    if let name = r["name"], let time = r["time"],
                       let info = ReminderInfo.parse(name: name, timeText: time) {
                        parsed.append(info)
                    }
                }
                viewModel.onRemindersFound?(parsed)
                return
            }

            let overdue = body["overdue"] as? Int ?? 0
            let names = body["names"] as? [String] ?? []

            if !GoogleTasksAPI.shared.isSignedIn {
                viewModel.onBadgeUpdate?(overdue, names)
            }
        }
    }
}
