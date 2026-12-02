import AppKit
import Carbon.HIToolbox
import ServiceManagement

final class GlobalShortcut {
    private let action: () -> Void
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private var isDown = false
    private(set) var binding: String?

    init(action: @escaping () -> Void) {
        self.action = action
        let target = GetApplicationEventTarget()
        var events = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let status = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == 0x424C4950, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
            if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
                shortcut.isDown = false
            } else if !shortcut.isDown {
                shortcut.isDown = true
                shortcut.action()
            }
            return noErr
        }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return }
        for (modifiers, name) in [(cmdKey, "⌘Space"), (optionKey, "⌥Space")] {
            if RegisterEventHotKey(UInt32(kVK_Space), UInt32(modifiers), EventHotKeyID(signature: 0x424C4950, id: 1),
                                   target, UInt32(kEventHotKeyExclusive), &hotKey) == noErr {
                binding = name
                break
            }
        }
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}

final class Blip: NSObject, NSApplicationDelegate {
    private let launcher = Launcher()
    private var index: AppIndex?
    private var shortcut: GlobalShortcut?

    func applicationDidFinishLaunching(_ notification: Notification) {
        shortcut = GlobalShortcut { [launcher] in launcher.toggle() }
        if let binding = shortcut?.binding {
            NSLog("Blip shortcut: %@", binding)
        } else {
            NSLog("Blip could not register ⌘Space or ⌥Space. Reopen Blip to search.")
        }
        index = AppIndex(update: launcher.update)
        registerAtLogin()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        launcher.show()
        return false
    }

    private func registerAtLogin() {
        let path = Bundle.main.bundleURL.standardizedFileURL.path
        let userApps = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        // A build or a copy opened from Downloads must not install a login item.
        guard path.hasPrefix("/Applications/") || path.hasPrefix(userApps + "/") else { return }
        let service = SMAppService.mainApp
        guard service.status == .notRegistered else { return }
        do { try service.register() }
        catch { NSLog("Blip could not register at login: %@", error.localizedDescription) }
    }
}

#if BLIP_SMOKE
runSmoke()
#else
let app = NSApplication.shared
let delegate = Blip()
app.delegate = delegate
app.run()
#endif
