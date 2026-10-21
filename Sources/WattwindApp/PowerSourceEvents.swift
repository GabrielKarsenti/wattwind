import Foundation
import IOKit.ps

/// React to AC/charging transitions without making the status item poll faster.
/// Ignore routine capacity updates; the coalesced timer handles those.
final class PowerSourceEvents {
    private var source: CFRunLoopSource?
    private var lastState: String?
    private let onChange: () -> Void
    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<PowerSourceEvents>.fromOpaque(context).takeUnretainedValue().check()
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        check()
    }
    private func check() {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let provider = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?,
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }
        let charging = sources.contains {
            guard let description = IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] else { return false }
            return description[kIOPSIsChargingKey] as? Bool == true
        }
        let state = "\(provider):\(charging)"
        guard lastState != state else { return }
        lastState = state
        onChange()
    }
    deinit { if let source { CFRunLoopSourceInvalidate(source) } }
}
