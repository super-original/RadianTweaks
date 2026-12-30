import Foundation

/// The preferences a window's view reads.
@objc(RTShellPreferences) final class ShellPreferences: NSObject {
    /// Where the one for the bar of Saved Tabs is in them, in bytes. -1 if this Radian doesn't return them in a way HideSavedTabsBar.m can change.
    @objc static let savedTabsBar: Int = {
        guard let shell = RTClass(RTRadianShell), let read = Layout.type(of: "readPreferences", in: shell),
              let preferences = Layout.type(of: "settings", in: shell), Layout.result(ofFunctionWithoutParameters: read) == preferences,
              Layout.size(of: preferences) <= 32 else { return -1 }
        let fields = Layout.fields(ofStruct: preferences)
        // Those would be returned in other registers.
        guard !fields.contains(where: { $0.type is any BinaryFloatingPoint.Type }) else { return -1 }
        return fields.first { $0.name == "savedTabsBar" && $0.type == Bool.self }?.offset ?? -1
    }()
}
