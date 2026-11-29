//
//  SystemVolumeController.swift
//  TurtleSonic
//
//  Reads and sets the system-wide ("master") output volume and input (microphone)
//  volume of the *default* output/input devices through Core Audio, and keeps the
//  published values in sync when they change elsewhere (volume keys, System
//  Settings, another app) or when the default device changes (e.g. plugging in
//  headphones or a USB mic).
//
//  - Output uses `kAudioHardwareServiceDeviceProperty_VirtualMainVolume`, the same
//    virtual control the system volume slider drives.
//  - Input uses `kAudioDevicePropertyVolumeScalar` on the input scope: the main
//    element when the device exposes one, otherwise every settable channel element
//    (some USB mics only expose per-channel gain).
//
//  It also lists the output and input devices and can switch the system default to
//  one of them (`selectOutputDevice` / `selectInputDevice`) by setting
//  `kAudioHardwarePropertyDefault{Output,SystemOutput,Input}Device`. That is what the
//  Sound pane in System Settings does; it needs no entitlement or permission.
//
//  Mute uses `kAudioDevicePropertyMute` (main element, else every settable channel),
//  the same switch the system uses. Devices without one report `canMute… == false`.
//
//  Some devices have no software volume at all (HDMI/DisplayPort outputs, many
//  digital or aggregate devices). Those report `canAdjust… == false` and the UI
//  disables the slider rather than pretending it works. Reading or setting an
//  input device's volume does not require microphone permission; only capturing
//  audio does.
//

import AudioToolbox
import CoreAudio
import Foundation
import Observation

@MainActor
@Observable
final class SystemVolumeController {
    /// 0...1, as the system slider reports it.
    private(set) var outputVolume: Float = 0
    private(set) var inputVolume: Float = 0
    private(set) var canAdjustOutput = false
    private(set) var canAdjustInput = false

    /// Devices offered in the dropdowns, and the UID of whichever is the system default.
    private(set) var outputDevices: [AudioDeviceOption] = []
    private(set) var inputDevices: [AudioDeviceOption] = []
    private(set) var selectedOutputUID: String?
    private(set) var selectedInputUID: String?

    /// Mute state of the default devices. `canMute…` is false when the device has no
    /// mute switch, in which case the icon is not a button.
    private(set) var isOutputMuted = false
    private(set) var isInputMuted = false
    private(set) var canMuteOutput = false
    private(set) var canMuteInput = false

    @ObservationIgnored private var outputBinding: VolumeBinding!
    @ObservationIgnored private var inputBinding: VolumeBinding!
    @ObservationIgnored private var started = false
    @ObservationIgnored private var deviceListBlock: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var deviceListAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    @ObservationIgnored private let logger = AppLogger(subsystem: "com.TurtleSonic.TurtleSonic", category: "SystemVolume")

    // MARK: - Lifecycle

    /// Starts observing. Safe to call more than once.
    func start() {
        guard !started else { return }
        started = true

        outputBinding = VolumeBinding(
            defaultDeviceSelector: kAudioHardwarePropertyDefaultOutputDevice,
            scope: kAudioObjectPropertyScopeOutput,
            volumeSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume
        ) { [weak self] in self?.refresh() }

        inputBinding = VolumeBinding(
            defaultDeviceSelector: kAudioHardwarePropertyDefaultInputDevice,
            scope: kAudioObjectPropertyScopeInput,
            volumeSelector: kAudioDevicePropertyVolumeScalar
        ) { [weak self] in self?.refresh() }

        outputBinding.start()
        inputBinding.start()

        // Devices appearing or disappearing (USB/Bluetooth plugged in or out).
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        deviceListBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &deviceListAddress, DispatchQueue.main, block
        )
        refresh()
    }

    /// Removes every Core Audio listener. Call from `applicationWillTerminate`.
    func stop() {
        guard started else { return }
        started = false
        outputBinding.stop()
        inputBinding.stop()
        if let block = deviceListBlock {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &deviceListAddress, DispatchQueue.main, block
            )
            deviceListBlock = nil
        }
    }

    // MARK: - Control

    func setOutputVolume(_ volume: Float) {
        outputBinding.write(volume)
        refresh()
    }

    func setInputVolume(_ volume: Float) {
        inputBinding.write(volume)
        refresh()
    }

    func setOutputMuted(_ muted: Bool) {
        outputBinding.writeMuted(muted)
        refresh()
    }

    func setInputMuted(_ muted: Bool) {
        inputBinding.writeMuted(muted)
        refresh()
    }

    /// Makes the device with this UID the system default output. Like System Settings'
    /// Sound pane, it moves the "sound effects" output along with it. TurtleSonic's
    /// mixer already follows the default output, so per-app volumes carry over.
    func selectOutputDevice(uid: String) {
        guard let option = outputDevices.first(where: { $0.id == uid }) else { return }
        let device = option.device.objectID
        let status = AudioDeviceCatalog.setDefault(device, selector: kAudioHardwarePropertyDefaultOutputDevice)
        if status == noErr {
            // Failure here only affects alert sounds; the main output has already moved.
            _ = AudioDeviceCatalog.setDefault(device, selector: kAudioHardwarePropertyDefaultSystemOutputDevice)
        } else {
            logger.error("Could not set default output device to \(option.title): OSStatus \(status)")
        }
        outputBinding.rebind()
        refresh()
    }

    /// Makes the device with this UID the system default input (microphone).
    func selectInputDevice(uid: String) {
        guard let option = inputDevices.first(where: { $0.id == uid }) else { return }
        let status = AudioDeviceCatalog.setDefault(option.device.objectID, selector: kAudioHardwarePropertyDefaultInputDevice)
        if status != noErr {
            logger.error("Could not set default input device to \(option.title): OSStatus \(status)")
        }
        inputBinding.rebind()
        refresh()
    }

    private func refresh() {
        canAdjustOutput = outputBinding.isAdjustable
        canAdjustInput = inputBinding.isAdjustable
        outputVolume = outputBinding.read() ?? 0
        inputVolume = inputBinding.read() ?? 0
        canMuteOutput = outputBinding.canMute
        canMuteInput = inputBinding.canMute
        isOutputMuted = outputBinding.readMuted()
        isInputMuted = inputBinding.readMuted()

        let devices = AudioDeviceCatalog.allDevices()
        outputDevices = AudioDevicePicker.options(from: devices, direction: .output)
        inputDevices = AudioDevicePicker.options(from: devices, direction: .input)
        selectedOutputUID = outputBinding.currentDeviceUID
        selectedInputUID = inputBinding.currentDeviceUID
    }
}

/// Core Audio device enumeration and default-device switching.
private enum AudioDeviceCatalog {
    static func allDevices() -> [AudioDeviceInfo] {
        var address = globalAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }

        return ids.compactMap { id in
            guard let uid = uid(of: id), let name = string(of: id, selector: kAudioObjectPropertyName) else { return nil }
            return AudioDeviceInfo(
                objectID: id,
                uid: uid,
                name: name,
                outputChannels: channelCount(of: id, scope: kAudioObjectPropertyScopeOutput),
                inputChannels: channelCount(of: id, scope: kAudioObjectPropertyScopeInput),
                isHidden: isHidden(id),
                canBeDefaultOutput: canBeDefault(id, scope: kAudioObjectPropertyScopeOutput),
                canBeDefaultInput: canBeDefault(id, scope: kAudioObjectPropertyScopeInput)
            )
        }
    }

    static func uid(of device: AudioObjectID) -> String? {
        string(of: device, selector: kAudioDevicePropertyDeviceUID)
    }

    /// Sets a system-wide default-device property (`kAudioHardwarePropertyDefault…Device`).
    static func setDefault(_ device: AudioObjectID, selector: AudioObjectPropertySelector) -> OSStatus {
        var address = globalAddress(selector)
        var value = device
        return AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &value
        )
    }

    private static func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func string(of object: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = globalAddress(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func channelCount(of device: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Whether the driver lets this device be the system default in `scope`. A device
    /// that doesn't answer is assumed to be allowed, so an odd driver never hides a
    /// real device.
    private static func canBeDefault(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceCanBeDefaultDevice,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return true }
        return value != 0
    }

    private static func isHidden(_ device: AudioObjectID) -> Bool {
        var address = globalAddress(kAudioDevicePropertyIsHidden)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return false }
        return value != 0
    }
}

/// Follows one default device (output or input) and its volume control: re-binds
/// when the default device changes and reports every external volume change.
private final class VolumeBinding {
    private let defaultDeviceSelector: AudioObjectPropertySelector
    private let scope: AudioObjectPropertyScope
    private let volumeSelector: AudioObjectPropertySelector
    private let onChange: () -> Void

    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    /// Elements that currently carry a settable volume (`[main]`, or channel numbers).
    private var elements: [AudioObjectPropertyElement] = []

    private var defaultDeviceAddress: AudioObjectPropertyAddress
    private var defaultDeviceBlock: AudioObjectPropertyListenerBlock?
    private var volumeBlock: AudioObjectPropertyListenerBlock?
    private var volumeAddresses: [AudioObjectPropertyAddress] = []

    /// Elements that carry a settable mute switch (`[main]`, or channel numbers).
    private var muteElements: [AudioObjectPropertyElement] = []
    private var muteBlock: AudioObjectPropertyListenerBlock?
    private var muteAddresses: [AudioObjectPropertyAddress] = []

    var isAdjustable: Bool { !elements.isEmpty }

    /// False for devices with no mute switch (many USB mics, HDMI outputs).
    var canMute: Bool { !muteElements.isEmpty }

    /// True when every mute element is on; false when there is no mute switch.
    func readMuted() -> Bool {
        guard canMute else { return false }
        let values = muteElements.compactMap { element -> UInt32? in
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: scope, mElement: element)
            var value: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else { return nil }
            return value
        }
        return !values.isEmpty && values.allSatisfy { $0 != 0 }
    }

    func writeMuted(_ muted: Bool) {
        guard canMute else { return }
        var value: UInt32 = muted ? 1 : 0
        for element in muteElements {
            var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: scope, mElement: element)
            AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        }
    }

    /// UID of the device this binding is currently following, nil when there is none.
    var currentDeviceUID: String? {
        deviceID == AudioObjectID(kAudioObjectUnknown) ? nil : AudioDeviceCatalog.uid(of: deviceID)
    }

    init(
        defaultDeviceSelector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        volumeSelector: AudioObjectPropertySelector,
        onChange: @escaping () -> Void
    ) {
        self.defaultDeviceSelector = defaultDeviceSelector
        self.scope = scope
        self.volumeSelector = volumeSelector
        self.onChange = onChange
        defaultDeviceAddress = AudioObjectPropertyAddress(
            mSelector: defaultDeviceSelector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    func start() {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.rebind()
                self?.onChange()
            }
        }
        defaultDeviceBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &defaultDeviceAddress, DispatchQueue.main, block
        )
        rebind()
    }

    func stop() {
        if let block = defaultDeviceBlock {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &defaultDeviceAddress, DispatchQueue.main, block
            )
            defaultDeviceBlock = nil
        }
        removeVolumeListeners()
    }

    /// Mean volume across the bound elements, or nil when there is no usable control.
    func read() -> Float? {
        guard isAdjustable else { return nil }
        let values = elements.compactMap { element -> Float? in
            var address = AudioObjectPropertyAddress(mSelector: volumeSelector, mScope: scope, mElement: element)
            var value = Float32(0)
            var size = UInt32(MemoryLayout<Float32>.size)
            guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else { return nil }
            return value
        }
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Float(values.count)
    }

    /// Sets every bound element to the same clamped value.
    func write(_ volume: Float) {
        guard isAdjustable else { return }
        var value = Float32(min(max(volume, 0), 1))
        for element in elements {
            var address = AudioObjectPropertyAddress(mSelector: volumeSelector, mScope: scope, mElement: element)
            AudioObjectSetPropertyData(deviceID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        }
    }

    // MARK: - Binding

    /// Re-reads the default device and re-attaches the volume listeners to it.
    func rebind() {
        removeVolumeListeners()
        deviceID = Self.readDefaultDevice(selector: defaultDeviceSelector)
        elements = []
        muteElements = []
        guard deviceID != AudioObjectID(kAudioObjectUnknown) else { return }

        elements = settableElements(for: volumeSelector)
        muteElements = settableElements(for: kAudioDevicePropertyMute)

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.onChange() }
        }
        if !elements.isEmpty {
            volumeBlock = block
            volumeAddresses = elements.map {
                AudioObjectPropertyAddress(mSelector: volumeSelector, mScope: scope, mElement: $0)
            }
            for index in volumeAddresses.indices {
                AudioObjectAddPropertyListenerBlock(deviceID, &volumeAddresses[index], DispatchQueue.main, block)
            }
        }
        if !muteElements.isEmpty {
            muteBlock = block
            muteAddresses = muteElements.map {
                AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: scope, mElement: $0)
            }
            for index in muteAddresses.indices {
                AudioObjectAddPropertyListenerBlock(deviceID, &muteAddresses[index], DispatchQueue.main, block)
            }
        }
    }

    private func removeVolumeListeners() {
        if let block = volumeBlock {
            for index in volumeAddresses.indices {
                AudioObjectRemovePropertyListenerBlock(deviceID, &volumeAddresses[index], DispatchQueue.main, block)
            }
        }
        volumeBlock = nil
        volumeAddresses = []
        if let block = muteBlock {
            for index in muteAddresses.indices {
                AudioObjectRemovePropertyListenerBlock(deviceID, &muteAddresses[index], DispatchQueue.main, block)
            }
        }
        muteBlock = nil
        muteAddresses = []
    }

    /// The device's main element when it is settable for `selector`, otherwise every
    /// settable channel element.
    private func settableElements(for selector: AudioObjectPropertySelector) -> [AudioObjectPropertyElement] {
        if isSettable(selector: selector, element: kAudioObjectPropertyElementMain) {
            return [kAudioObjectPropertyElementMain]
        }
        return (1...8).map { AudioObjectPropertyElement($0) }
            .filter { isSettable(selector: selector, element: $0) }
    }

    private func isSettable(selector: AudioObjectPropertySelector, element: AudioObjectPropertyElement) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var settable = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr && settable.boolValue
    }

    private static func readDefaultDevice(selector: AudioObjectPropertySelector) -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID)
        return status == noErr ? deviceID : AudioObjectID(kAudioObjectUnknown)
    }
}
