import CoreAudio
import Foundation
import IOKit.ps
import MikoPetCore

@MainActor
final class PowerSourceMonitor {
    var onChange: ((PowerSourceSnapshot) -> Void)?
    private var source: CFRunLoopSource?

    func start() {
        guard source == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        source = IOPSNotificationCreateRunLoopSource({ pointer in
            guard let pointer else { return }
            let monitor = Unmanaged<PowerSourceMonitor>.fromOpaque(pointer).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.refresh() }
        }, context)?.takeRetainedValue()
        guard let source else { onChange?(.neutral); return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        refresh()
    }

    func stop() {
        if let source { CFRunLoopSourceInvalidate(source) }
        source = nil
    }

    private func refresh() {
        onChange?(Self.readSnapshot())
    }

    private static func readSnapshot() -> PowerSourceSnapshot {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return .neutral }
        for source in sources {
            guard let fields = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  fields[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  fields[kIOPSIsPresentKey] as? Bool == true,
                  let state = fields[kIOPSPowerSourceStateKey] as? String,
                  state == kIOPSACPowerValue || state == kIOPSBatteryPowerValue,
                  let capacity = fields[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = fields[kIOPSMaxCapacityKey] as? Int,
                  maximum > 0, (0...maximum).contains(capacity)
            else { continue }
            return .init(hasBattery: true, isOnACPower: state == kIOPSACPowerValue,
                         batteryPercent: Int(100 * Double(capacity) / Double(maximum)))
        }
        return .neutral
    }
}

@MainActor
final class AudioOutputMonitor {
    // Keep the ObjC block ABI at both HAL calls; bridging a Swift closure twice changes its identity.
    typealias Listener = @convention(block) (UInt32, UnsafePointer<AudioObjectPropertyAddress>) -> Void
    typealias ListenerOperation = @convention(c) (
        AudioObjectID, UnsafePointer<AudioObjectPropertyAddress>, DispatchQueue?, @escaping Listener
    ) -> OSStatus
    private let addListener: ListenerOperation
    private let removeListener: ListenerOperation
    private let readProperty: @MainActor (AudioObjectID, AudioObjectPropertyAddress) -> UInt32?
    var onChange: ((Bool) -> Void)?
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var defaultAddress = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                           mScope: kAudioObjectPropertyScopeGlobal,
                                                           mElement: kAudioObjectPropertyElementMain)
    private var runningAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                           mScope: kAudioObjectPropertyScopeGlobal,
                                                           mElement: kAudioObjectPropertyElementMain)
    private var device: AudioObjectID?
    private var defaultListener: Listener?
    private var runningListener: Listener?

    init(addListener: ListenerOperation = AudioObjectAddPropertyListenerBlock,
         removeListener: ListenerOperation = AudioObjectRemovePropertyListenerBlock,
         readProperty: @escaping @MainActor (AudioObjectID, AudioObjectPropertyAddress) -> UInt32? = AudioOutputMonitor.read) {
        self.addListener = addListener
        self.removeListener = removeListener
        self.readProperty = readProperty
    }

    func start() {
        guard defaultListener == nil else { return }
        let listener: Listener = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refreshDevice() }
        }
        guard addListener(system, &defaultAddress, .main, listener) == noErr
        else { onChange?(false); return }
        defaultListener = listener
        refreshDevice()
    }

    func stop() {
        if let defaultListener {
            _ = removeListener(system, &defaultAddress, .main, defaultListener)
        }
        defaultListener = nil
        detachDevice()
    }

    private func detachDevice() {
        if let device, let runningListener {
            _ = removeListener(device, &runningAddress, .main, runningListener)
        }
        device = nil
        runningListener = nil
    }

    private func refreshDevice() {
        guard defaultListener != nil else { return }
        let output = readProperty(system, defaultAddress)
        if let output, device == output { refreshActivity(); return }
        detachDevice()
        onChange?(false)
        guard let output, output != kAudioObjectUnknown else { return }
        let listener: Listener = { [weak self] _, _ in
            MainActor.assumeIsolated {
                if self?.device == output { self?.refreshActivity() }
            }
        }
        guard addListener(output, &runningAddress, .main, listener) == noErr else { return }
        runningListener = listener
        device = output
        refreshActivity()
    }

    private func refreshActivity() {
        guard let device else { return }
        onChange?((readProperty(device, runningAddress) ?? 0) != 0)
    }

    private static func read(_ object: AudioObjectID, address: AudioObjectPropertyAddress) -> UInt32? {
        var address = address
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
              size == MemoryLayout<UInt32>.size else { return nil }
        return value
    }
}
