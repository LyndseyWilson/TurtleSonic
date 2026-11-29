//
//  ContentView.swift
//  TurtleSonic
//
//  Created by Lyndsey Wilson on 8/11/26.
//

import SwiftUI

struct ContentView: View {
    var processMonitor: AudioProcessMonitor
    var mixerEngine: AudioMixerEngine
    var systemVolume: SystemVolumeController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            sectionDivider
            masterSection
            sectionDivider
            if processMonitor.apps.isEmpty {
                emptyState
            } else {
                appList
            }
        }
        .frame(width: 300, height: 420)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            processMonitor.start()
        }
    }

    private var header: some View {
        HStack {
            Text("TurtleSonic")
                .font(.headline)
            Spacer()
        }
        .padding(12)
    }

    private var sectionDivider: some View {
        Divider()
            .overlay(Color.white.opacity(0.1))
    }

    /// System-wide output and microphone volume, pinned above the per-app list.
    private var masterSection: some View {
        VStack(spacing: 0) {
            MasterVolumeRow(
                systemImage: "speaker.wave.2.fill",
                mutedSystemImage: "speaker.slash.fill",
                title: "Master Volume",
                isMuted: Binding(
                    get: { systemVolume.isOutputMuted },
                    set: { systemVolume.setOutputMuted($0) }
                ),
                canMute: systemVolume.canMuteOutput,
                value: Binding(
                    get: { systemVolume.outputVolume },
                    set: { systemVolume.setOutputVolume($0) }
                ),
                isAvailable: systemVolume.canAdjustOutput,
                unavailableHint: "The current output device has no software volume control.",
                devices: systemVolume.outputDevices,
                selectedDeviceUID: Binding(
                    get: { systemVolume.selectedOutputUID },
                    set: { if let uid = $0 { systemVolume.selectOutputDevice(uid: uid) } }
                )
            )
            MasterVolumeRow(
                systemImage: "mic.fill",
                mutedSystemImage: "mic.slash.fill",
                title: "Master Mic",
                isMuted: Binding(
                    get: { systemVolume.isInputMuted },
                    set: { systemVolume.setInputMuted($0) }
                ),
                canMute: systemVolume.canMuteInput,
                value: Binding(
                    get: { systemVolume.inputVolume },
                    set: { systemVolume.setInputVolume($0) }
                ),
                isAvailable: systemVolume.canAdjustInput,
                unavailableHint: "No input device with a software volume control is selected.",
                devices: systemVolume.inputDevices,
                selectedDeviceUID: Binding(
                    get: { systemVolume.selectedInputUID },
                    set: { if let uid = $0 { systemVolume.selectInputDevice(uid: uid) } }
                )
            )
        }
        .padding(.vertical, 4)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "speaker.slash")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("No apps producing sound")
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var appList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(processMonitor.apps) { app in
                    AppRow(app: app, mixerEngine: mixerEngine)
                }
            }
        }
    }
}

/// Small caption shown under a slider tick.
private struct TickLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
    }
}

/// One master control: icon, label and a device dropdown on the first line, a 0...1
/// slider below. The slider is disabled (with a tooltip) when the current device has
/// no software volume; the dropdown stays usable so you can switch away from it.
private struct MasterVolumeRow: View {
    let systemImage: String
    let mutedSystemImage: String
    let title: String
    @Binding var isMuted: Bool
    let canMute: Bool
    @Binding var value: Float
    let isAvailable: Bool
    let unavailableHint: String
    let devices: [AudioDeviceOption]
    @Binding var selectedDeviceUID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                // Clicking the icon toggles mute (when the device has a mute switch).
                Button {
                    isMuted.toggle()
                } label: {
                    Image(systemName: isMuted ? mutedSystemImage : systemImage)
                        .frame(width: 20, height: 20)
                        .foregroundStyle(isMuted ? Color.red : (isAvailable ? .primary : .secondary))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canMute)
                .help(canMute ? (isMuted ? "Unmute \(title)" : "Mute \(title)") : "This device has no mute control.")
                .accessibilityLabel(isMuted ? "Unmute \(title)" : "Mute \(title)")

                Text(title)
                    .font(.callout)
                    .lineLimit(1)
                    .foregroundStyle(isAvailable ? .primary : .secondary)

                Spacer(minLength: 8)

                Picker(title, selection: $selectedDeviceUID) {
                    ForEach(devices) { option in
                        Text(option.title).tag(Optional(option.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: 160)
                .disabled(devices.count < 2)
            }

            // 100% is the slider's maximum (right end). SwiftUI draws tick *dots* evenly
            // spaced by count, not at their values (a single tick lands mid-track), so
            // a tick at each end is what puts the 100% dot at the right end. Labels do
            // follow the values.
            Slider(value: $value, in: 0...1) {
                Text(title)
            } ticks: {
                SliderTick(0.0) { TickLabel(text: "0%") }
                SliderTick(1.0) { TickLabel(text: "100%") }
            }
            .labelsHidden()
            .controlSize(.mini)
            .disabled(!isAvailable)
            .padding(.leading, 28)
            .help(isAvailable ? "" : unavailableHint)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

private struct AppRow: View {
    let app: SoundProducingApp
    let mixerEngine: AudioMixerEngine

    private var gainBinding: Binding<Float> {
        Binding(
            get: { mixerEngine.gain(forGroupKey: app.id) },
            set: { newGain in
                mixerEngine.setGain(newGain, forGroupKey: app.id, memberPIDs: app.memberPIDs)
                // Remember the volume across relaunches/reboots. The store debounces the
                // disk write; unity removes the saved entry.
                AppSettingsStore.shared.setVolume(newGain, forKeys: app.settingsKeyCandidates)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(nsImage: app.icon)
                    .resizable()
                    .frame(width: 24, height: 24)

                Text(app.displayName)
                    .lineLimit(1)
                    .foregroundStyle(.primary)

                Spacer()

                Circle()
                    .fill(app.isProducingSound ? Color.green : Color.clear)
                    .frame(width: 8, height: 8)
            }

            // Range is 0...2 (up to +100% boost), so unity (100%) is the midpoint. A
            // single tick is drawn mid-track, which is exactly where 100% is.
            Slider(value: gainBinding, in: 0...2) {
                Text(app.displayName)
            } ticks: {
                SliderTick(1.0) { TickLabel(text: "100%") }
            }
            .labelsHidden()
            .controlSize(.mini)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

#Preview {
    ContentView(processMonitor: AudioProcessMonitor(), mixerEngine: AudioMixerEngine(), systemVolume: SystemVolumeController())
        .preferredColorScheme(.dark)
}
