import Carbon
import Foundation
import UCFixCore

/// Carbon Text Input Source Services. Call on the main thread.
final class TISInputSources: InputSourceSystem {
    func currentSource() -> InputSourceInfo? {
        guard let s = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return info(s)
    }

    func selectableSources() -> [InputSourceInfo] {
        sources().compactMap(info)
    }

    @discardableResult
    func select(id: String) -> Bool {
        guard let s = sources().first(where: { string(kTISPropertyInputSourceID, of: $0) == id }) else { return false }
        return TISSelectInputSource(s) == noErr
    }

    private func sources() -> [TISInputSource] {
        let filter = [kTISPropertyInputSourceIsSelectCapable as String: true,
                      kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else { return [] }
        return list
    }

    private func info(_ s: TISInputSource) -> InputSourceInfo? {
        guard let id = string(kTISPropertyInputSourceID, of: s) else { return nil }
        var langs: [String] = []
        if let p = TISGetInputSourceProperty(s, kTISPropertyInputSourceLanguages) {
            langs = (Unmanaged<CFArray>.fromOpaque(p).takeUnretainedValue() as? [String]) ?? []
        }
        return InputSourceInfo(id: id, name: string(kTISPropertyLocalizedName, of: s) ?? id, languages: langs)
    }

    private func string(_ key: CFString, of s: TISInputSource) -> String? {
        guard let p = TISGetInputSourceProperty(s, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
    }

    /// Fires for every selected-input-source change (menu, Ctrl+Space, Globe key, our own selects).
    static func observeChanges(_ handler: @escaping () -> Void) -> NSObjectProtocol {
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main) { _ in handler() }
    }
}
