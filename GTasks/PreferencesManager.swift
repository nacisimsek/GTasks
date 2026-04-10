import Foundation
import ServiceManagement

class PreferencesManager: ObservableObject {
    @Published var launchAtLogin: Bool {
        didSet {
            if launchAtLogin {
                try? SMAppService.mainApp.register()
            } else {
                try? SMAppService.mainApp.unregister()
            }
        }
    }

    init() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
