import AppKit
import SwiftUI
import RexsideCore

/// The settings window: only what Rex can't do for itself — the language and where the panel sits. No repos (they come from
/// the directories open in Rex), no hotkey, no notifications.
struct SettingsView: View {
    @Bindable var store: SettingsStore

    var body: some View {
        Form {
            Section(L("Language", zh: "语言")) {
                Picker(L("Display language", zh: "界面语言"), selection: $store.settings.language) {
                    Text(L("System", zh: "跟随系统")).tag(AppLanguage.system)
                    Text(verbatim: "English").tag(AppLanguage.english)
                    Text(verbatim: "简体中文").tag(AppLanguage.chinese) // i18n-exempt: endonym
                }
            }
            Section(L("Sidebar", zh: "侧栏")) {
                Picker(L("Side of the Rex window", zh: "贴在 Rex 窗口的"), selection: $store.settings.panelSide) {
                    Text(L("Right", zh: "右边")).tag(PanelSide.right)
                    Text(L("Left", zh: "左边")).tag(PanelSide.left)
                }
                .pickerStyle(.segmented)
                Toggle(L("Make room beside Rex", zh: "让 Rex 窗口让位"), isOn: $store.settings.rexYields)
                Text(L("When the sidebar doesn't fit beside the Rex window, narrow Rex a little to make room; when off, the sidebar covers the window's edge.",
                       zh: "Rex 窗口旁边放不下侧栏时，把 Rex 窗口缩窄一点让出位置；关掉时侧栏盖住窗口边缘。"))
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
            Section(L("Appearance", zh: "外观")) {
                LabeledContent(L("Follows Rex.app", zh: "跟随 Rex.app"), value: RexLook.shared.palette.name)
                Text(L("Colors, light or dark, and window glass all follow Rex.app's settings; change the theme in Rex.app and this follows.",
                       zh: "颜色、深浅色和窗口玻璃都跟 Rex.app 的设置走，在 Rex.app 里换主题这里会跟着变。"))
                    .font(.caption).foregroundStyle(Theme.secondary)
            }
            if let err = store.lastError {
                Text(L("Couldn't save settings: \(err)", zh: "保存设置失败：\(err)")).foregroundStyle(Theme.error)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .frame(minWidth: 440, minHeight: 320)
    }
}

/// The settings window (one instance).
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    private let headless: Bool
    private var titleLoop: ObservationLoop<String>?

    init(store: SettingsStore, headless: Bool) {
        self.headless = headless
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.identifier = NSUserInterfaceItemIdentifier("settings")
        titleLoop = ObservationLoop(value: { L("Rexside Settings", zh: "Rexside 设置") }) { [weak window] in window?.title = $0 }
        titleLoop?.arm()
        window.title = L("Rexside Settings", zh: "Rexside 设置")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: SettingsView(store: store))
        window.setContentSize(NSSize(width: 480, height: 300))
        window.center()
    }

    func show() { WindowPresenter.show(window, headless: headless, activateApp: true) }
}
