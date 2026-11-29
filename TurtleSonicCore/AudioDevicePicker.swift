//
//  AudioDevicePicker.swift
//  TurtleSonic
//
//  Pure logic behind the Master Volume / Master Mic device dropdowns: which of the
//  system's audio devices are worth offering for output or input, in what order, and
//  under what label. The Core Audio plumbing that builds `AudioDeviceInfo` values and
//  makes the switch lives in `SystemVolumeController`; keeping this part free of
//  hardware means it can be unit tested.
//

import Foundation

/// A Core Audio device as the picker sees it.
nonisolated struct AudioDeviceInfo: Identifiable, Hashable, Sendable {
    /// `AudioObjectID`; only valid until the device is unplugged.
    let objectID: UInt32
    /// Stable across reboots and replugging, so it is what selection is keyed on.
    let uid: String
    let name: String
    let outputChannels: Int
    let inputChannels: Int
    let isHidden: Bool
    /// Whether the driver allows this device to be the system default in each
    /// direction. Virtual helper devices (e.g. Microsoft Teams Audio) say no, which is
    /// why System Settings doesn't list them.
    let canBeDefaultOutput: Bool
    let canBeDefaultInput: Bool

    var id: String { uid }
}

nonisolated enum AudioDeviceDirection: Sendable {
    case output
    case input
}

/// One dropdown entry: the device plus the label to show for it.
nonisolated struct AudioDeviceOption: Identifiable, Hashable, Sendable {
    let device: AudioDeviceInfo
    let title: String

    var id: String { device.uid }
}

nonisolated enum AudioDevicePicker {
    /// The devices to offer for `direction`: visible devices with at least one channel
    /// in that direction that the driver allows to be the default there, sorted by name. Devices that share a name (two HDMI
    /// endpoints of one display, say) get " (2)", " (3)", ... so they can be told apart.
    static func options(from devices: [AudioDeviceInfo], direction: AudioDeviceDirection) -> [AudioDeviceOption] {
        let usable = devices
            .filter { device in
                guard !device.isHidden, !device.uid.isEmpty else { return false }
                switch direction {
                case .output: return device.outputChannels > 0 && device.canBeDefaultOutput
                case .input: return device.inputChannels > 0 && device.canBeDefaultInput
                }
            }
            .sorted { lhs, rhs in
                switch lhs.name.localizedStandardCompare(rhs.name) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: return lhs.uid < rhs.uid
                }
            }

        var seen: [String: Int] = [:]
        return usable.map { device in
            let occurrence = (seen[device.name] ?? 0) + 1
            seen[device.name] = occurrence
            let title = occurrence == 1 ? device.name : "\(device.name) (\(occurrence))"
            return AudioDeviceOption(device: device, title: title)
        }
    }
}
