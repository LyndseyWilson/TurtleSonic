//
//  MicrophoneUsageMonitor.swift
//  TurtleSonic
//
//  Reports, live and without polling, whether any other process is currently
//  capturing audio input (a call, a recording, dictation...), so the menu bar icon
//  can show a "mic is on" indicator.
//
//  Core Audio properties used (verified against CoreAudio.framework/Headers/AudioHardware.h):
//   - kAudioHardwarePropertyProcessObjectList (system object): every client process
//     connected to the HAL; its listener tells us when processes appear or exit.
//   - kAudioProcessPropertyPID: the process's pid (used to exclude TurtleSonic itself).
//   - kAudioProcessPropertyIsRunningInput: true while that process has an active
//     *input* stream, on any input device (not just the default one). This is the
//     value we READ -- but measured on macOS 26, its own change listener never fires.
//   - kAudioDevicePropertyDeviceIsRunningSomewhere (every device) and
//     kAudioProcessPropertyIsRunning (every process): these DO fire, within a
//     millisecond or so of an app starting/stopping capture, so they are used only as
//     *triggers* to re-read the per-process input state above. (Device-level alone
//     can't decide, since a headset's output playing also sets it.)
//
//  Reading these properties needs no microphone permission. TurtleSonic's own taps
//  are output-side, and its pid is excluded regardless.
//

import AudioToolbox
import CoreAudio
import Foundation

@MainActor
final class MicrophoneUsageMonitor {
    /// True while at least one other process is capturing audio input.
    private(set) var isMicInUse = false
    /// Called on the main thread whenever `isMicInUse` flips.
    var onChange: ((Bool) -> Void)?

    private struct Tracked {
        let pid: pid_t
        var address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private var tracked: [AudioObjectID: Tracked] = [:]
    private var trackedDevices: [AudioObjectID: Tracked] = [:]
    private var processListBlock: AudioObjectPropertyListenerBlock?
    private var processListAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    private var deviceListBlock: AudioObjectPropertyListenerBlock?
    private var deviceListAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    /// Pending delayed re-read; see `trigger()`.
    private var recheckTask: Task<Void, Never>?
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private var started = false

    // MARK: - Lifecycle

    /// Safe to call more than once.
    func start() {
        guard !started else { return }
        started = true

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.syncListeners() }
        }
        processListBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &processListAddress, DispatchQueue.main, block
        )
        // Devices come and go too (plugging in a USB mic or headset).
        deviceListBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &deviceListAddress, DispatchQueue.main, block
        )
        syncListeners()
    }

    /// Removes every listener. Call from `applicationWillTerminate`.
    func stop() {
        guard started else { return }
        started = false
        if let block = processListBlock {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &processListAddress, DispatchQueue.main, block
            )
            processListBlock = nil
        }
        if let block = deviceListBlock {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &deviceListAddress, DispatchQueue.main, block
            )
            deviceListBlock = nil
        }
        recheckTask?.cancel()
        recheckTask = nil
        for objectID in Array(tracked.keys) {
            untrack(objectID, in: &tracked)
        }
        for objectID in Array(trackedDevices.keys) {
            untrack(objectID, in: &trackedDevices)
        }
    }

    // MARK: - Tracking

    /// Reconciles the per-process and per-device listeners with what currently exists,
    /// then recomputes.
    private func syncListeners() {
        let processes = Set(Self.readObjectList(kAudioHardwarePropertyProcessObjectList))
        for objectID in tracked.keys where !processes.contains(objectID) {
            untrack(objectID, in: &tracked)
        }
        for objectID in processes where tracked[objectID] == nil {
            guard let pid = Self.readPID(of: objectID), pid != ownPID else { continue }
            if let entry = addListener(to: objectID, selector: kAudioProcessPropertyIsRunning, pid: pid) {
                tracked[objectID] = entry
            }
        }

        let devices = Set(Self.readObjectList(kAudioHardwarePropertyDevices))
        for objectID in trackedDevices.keys where !devices.contains(objectID) {
            untrack(objectID, in: &trackedDevices)
        }
        for objectID in devices where trackedDevices[objectID] == nil {
            if let entry = addListener(to: objectID, selector: kAudioDevicePropertyDeviceIsRunningSomewhere, pid: 0) {
                trackedDevices[objectID] = entry
            }
        }
        trigger()
    }

    private func addListener(to objectID: AudioObjectID, selector: AudioObjectPropertySelector, pid: pid_t) -> Tracked? {
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.trigger() }
        }
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectAddPropertyListenerBlock(objectID, &address, DispatchQueue.main, block) == noErr else { return nil }
        return Tracked(pid: pid, address: address, block: block)
    }

    private func untrack(_ objectID: AudioObjectID, in dictionary: inout [AudioObjectID: Tracked]) {
        guard var entry = dictionary.removeValue(forKey: objectID) else { return }
        // Fails harmlessly when the process/device (and its object) has already gone away.
        AudioObjectRemovePropertyListenerBlock(objectID, &entry.address, DispatchQueue.main, entry.block)
    }

    /// A notification arrived: re-read now, and once more shortly after in case the
    /// per-process input flag settled a moment after the notification that woke us.
    private func trigger() {
        recompute()
        recheckTask?.cancel()
        recheckTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.recompute()
        }
    }

    private func recompute() {
        let inUse = tracked.keys.contains { Self.readIsRunningInput(of: $0) }
        guard inUse != isMicInUse else { return }
        isMicInUse = inUse
        onChange?(inUse)
    }

    // MARK: - Core Audio reads

    private static func readObjectList(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids
    }

    private static func readPID(of objectID: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid = pid_t(0)
        var size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &pid) == noErr ? pid : nil
    }

    private static func readIsRunningInput(of objectID: AudioObjectID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningInput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr && value != 0
    }
}
