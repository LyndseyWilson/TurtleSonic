//
//  AudioMixerEngine.swift
//  TurtleSonic
//
//  Implements the per-app volume mixer: for each app the user has moved a slider
//  away from unity gain, taps that app's rendered audio via Core Audio's HAL
//  "Process Tap" API (macOS 14.2+), scales the tapped samples by a user-controlled
//  gain, sums every active app's scaled samples together, and writes the mix to the
//  real default output device. There is no general API to reach into an arbitrary
//  app and change its own internal volume, so this is the only approach that
//  generalizes to every kind of app (communication apps included), per the
//  project's own architectural conclusion (see projectDefinition.text).
//
//  Every Core Audio symbol below was confirmed against the real headers shipped in
//  this machine's Xcode 26.6 SDK (not assumed from memory):
//   - CoreAudio.framework/Headers/CATapDescription.h
//   - CoreAudio.framework/Headers/AudioHardwareTapping.h
//   - CoreAudio.framework/Headers/AudioHardware.h (AudioAggregateDevice constants,
//     AudioDeviceCreateIOProcIDWithBlock, Tap/Process object properties)
//  and cross-checked against insidegui/AudioCap (github.com/insidegui/AudioCap), a
//  real, compiling, MIT-licensed sample that uses this exact API surface (single
//  process taps + a private aggregate device) to record system/per-app audio --
//  used here to confirm exact Swift-imported spellings (e.g. `CATapDescription`'s
//  ObjC `UUID` property imports into Swift as `.uuid`, `CATapMutedWhenTapped`
//  imports as `.mutedWhenTapped`) and CFDictionary value shapes that the header
//  comments alone don't fully pin down.
//
//  Architecture
//  ------------
//  - One `CATapDescription(stereoMixdownOfProcesses:)` tap per app GROUP (i.e. one
//    tap covers every member PID of a `SoundProducingApp`, e.g. all of Chrome's
//    renderer helpers at once), with `.muteBehavior = .mutedWhenTapped` so the
//    group's audio is captured by the tap instead of also playing directly to
//    hardware while something is reading the tap.
//  - Taps are created LAZILY: only once a group's slider first moves away from
//    1.0 (unity). This is a deliberate choice over tapping every visible
//    sound-producing app up front: process taps are a real, if lightweight,
//    per-process resource (and, on a signed build, the *first* tap created
//    triggers a one-time TCC "capture audio" permission prompt) -- there is no
//    reason to pay that cost, or hold that resource open, for an app the user has
//    never actually asked to adjust. Once a group's gain is back at unity (1.0,
//    with a small snap tolerance) and has stayed there for `unityReleaseDelay`,
//    its tap is destroyed again: that restores the app's normal, unmuted direct
//    output and removes it from the mixing path entirely. The delay (rather than
//    destroying immediately) avoids tap/aggregate-device rebuild churn while the
//    user is still dragging the slider across the 100% mark. (Taps are also
//    destroyed when their app quits.)
//  - REQUIRES the `NSAudioCaptureUsageDescription` Info.plist key (supplied by
//    Config/TurtleSonic-Info.plist). Without it macOS never prompts for, and never
//    grants, "System Audio Recording" permission; tap creation still succeeds, the
//    `.mutedWhenTapped` mute still engages, but every tap buffer is all zeros -- so
//    the tapped app goes completely silent (the 0.0.1 "slider mutes the app" bug).
//  - All currently-active per-app taps, plus the system's real default output
//    device (as the aggregate's main sub-device), are combined into a single
//    private `AudioAggregateDevice`. A single `AudioDeviceIOProc` (registered via
//    `AudioDeviceCreateIOProcIDWithBlock`) attached to that aggregate reads each
//    tap's buffer from `inInputData` (confirmed via AudioCap: for an aggregate
//    built from one tap, `inInputData` *is* that tap's captured audio), applies
//    that app's current gain with a short ramp to avoid zipper noise, sums all
//    apps' scaled samples together, and writes the result to `outOutputData`,
//    which Core Audio then sends on to the real output device.
//  - The aggregate + IOProc are torn down and rebuilt whenever the set of active
//    taps changes (an app was newly tapped, or a tapped app quit) or when the
//    system default output device changes (a listener on
//    `kAudioHardwarePropertyDefaultOutputDevice` triggers a rebuild against the
//    new device's UID). The underlying per-app taps themselves are NOT recreated
//    for an output-device change, only the aggregate/IOProc wrapping them --
//    avoiding an unnecessary new TCC-relevant tap object and preserving each
//    group's current/ramped gain across the rebuild.
//
//  Known limitations / assumptions worth flagging explicitly (see the Phase 2
//  report for full detail):
//   - The mapping from `inInputData`'s buffer *index* to a given tap is assumed to
//     be: the aggregate's tap streams are the TRAILING input buffers, in the order
//     taps were listed in `kAudioAggregateDeviceTapListKey`, one buffer per tap
//     (stereo mixdown). Any hardware input streams of the output sub-device (e.g. a
//     USB/Bluetooth headset or virtual device with a mic) come first, so tap `i`
//     lives at `inputBufferCount - tapCount + i`. This trailing-stream layout is
//     taken from observed behavior in other open-source tap-based mixers
//     (ronitsingh10/FineTune), not from a direct Apple doc citation. Bounds-checked
//     so a wrong mapping could mix the wrong app onto the wrong gain, but cannot
//     crash or go out of bounds.
//   - Mixing assumes Float32 samples (verified against each tap's own reported
//     `kAudioTapPropertyFormat` at creation time, with an error logged -- not a
//     crash -- if a tap ever reports otherwise) and handles the real output
//     device presenting a different channel count than a tap's stereo mixdown by
//     down-mixing (averaging) to mono or channel-duplicating up to the device's
//     channel count; true multichannel/surround remixing is out of scope.
//

import AudioToolbox
import Darwin
import Observation
import os

/// A running application's current mixer gain (1.0 = unchanged / unity) and,
/// once tapped, the live Core Audio objects backing that tap.
@MainActor
@Observable
final class AudioMixerEngine {

    /// Current target gain per app group key (`SoundProducingApp.id`). Absent
    /// entries default to 1.0 (unity/unchanged) -- see `gain(forGroupKey:)`.
    private(set) var gains: [String: Float] = [:]

    private let logger = AppLogger(subsystem: "com.TurtleSonic.TurtleSonic", category: "AudioMixerEngine")

    /// An exponential-smoothing ramp with roughly this time constant is used (see
    /// `MixerTapSlot.rampCoefficient`) so a slider drag never produces an audible
    /// click/zipper by snapping gain instantaneously.
    private static let rampDurationSeconds: Float = 0.025
    private static let defaultRampCoefficient: Float = 1.0 / (44_100 * rampDurationSeconds)

    /// MainActor-owned bookkeeping for a group's live tap. `targetGain` is a
    /// thread-safe box because it's written here (MainActor, when the user moves a
    /// slider) but read every audio IO cycle from Core Audio's real-time callback
    /// thread.
    private struct ActiveTap {
        var tapObjectID: AudioObjectID
        var tapUUID: UUID
        var memberPIDs: Set<pid_t>
        var targetGain: AtomicFloat
        var rampCoefficient: Float
    }

    /// How long a group's gain must stay at unity before its tap is destroyed.
    private static let unityReleaseDelay: Duration = .milliseconds(750)

    private var activeTaps: [String: ActiveTap] = [:]
    /// Pending "destroy this group's tap once it has stayed at unity" tasks.
    private var unityReleaseTasks: [String: Task<Void, Never>] = [:]
    /// Group keys in the exact order their tap dictionaries were appended to
    /// `kAudioAggregateDeviceTapListKey` the last time the aggregate was built --
    /// see the file header note on the buffer-index-to-tap mapping assumption.
    private var orderedGroupKeys: [String] = []

    private var aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    /// Dedicated serial queue for the mixing IOProc. Core Audio dispatches every
    /// IOBlock invocation on this queue *synchronously*, so it is effectively the
    /// mixing callback's single real-time thread.
    private let ioQueue = DispatchQueue(label: "com.TurtleSonic.TurtleSonic.AudioMixerEngine.io", qos: .userInteractive)

    private var defaultOutputDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var defaultOutputDeviceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private var started = false

    // MARK: - Lifecycle

    /// Starts observing the default output device. Safe to call multiple times;
    /// only the first call installs the listener. Does not create any taps --
    /// those are created lazily the first time a slider moves (see `setGain`).
    func start() {
        guard !started else { return }
        started = true

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.logger.info("Default output device changed; rebuilding mixer aggregate device")
                self.rebuildAggregateAndIOProc()
            }
        }
        defaultOutputDeviceListenerBlock = block

        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &defaultOutputDeviceAddress,
            DispatchQueue.main,
            block
        )
        if status != noErr {
            logger.error("Failed to add default output device listener: \(status)")
        }
    }

    /// Tears down everything: the IOProc, the aggregate device, every active
    /// process tap, and the default-output-device listener. Call from
    /// `applicationWillTerminate` (or similar) for clean shutdown.
    func stop() {
        guard started else { return }
        started = false

        if let block = defaultOutputDeviceListenerBlock {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &defaultOutputDeviceAddress,
                DispatchQueue.main,
                block
            )
            defaultOutputDeviceListenerBlock = nil
        }

        for task in unityReleaseTasks.values {
            task.cancel()
        }
        unityReleaseTasks.removeAll()

        tearDownAggregateAndIOProc()

        for tap in activeTaps.values {
            destroyTap(tap)
        }
        activeTaps.removeAll()
        orderedGroupKeys.removeAll()
        gains.removeAll()
    }

    // MARK: - Public gain API

    /// Whether a live tap currently exists for this group.
    func hasActiveTap(forGroupKey groupKey: String) -> Bool {
        activeTaps[groupKey] != nil
    }

    /// The current gain for a group; 1.0 (unity) if the user has never moved its
    /// slider away from the default.
    func gain(forGroupKey groupKey: String) -> Float {
        gains[groupKey] ?? 1.0
    }

    /// Called on every slider movement. Updates the published gain immediately
    /// (so the UI stays in sync even before a tap exists), ramps an already-active
    /// tap's gain toward the new value, or -- the first time a group's gain
    /// diverges from unity -- lazily creates that group's tap and rebuilds the
    /// mixing aggregate device to include it.
    func setGain(_ requestedGain: Float, forGroupKey groupKey: String, memberPIDs: Set<pid_t>) {
        // Gains within `GainMath.unityTolerance` of 1.0 snap to exactly 1.0 (a slider
        // detent at 100%), so "back to normal" is recognized despite float slider values.
        let gain = GainMath.snapped(requestedGain)
        gains[groupKey] = gain

        if let existing = activeTaps[groupKey] {
            existing.targetGain.value = gain
            if gain == 1.0 {
                scheduleUnityRelease(forGroupKey: groupKey)
            } else {
                cancelUnityRelease(forGroupKey: groupKey)
            }
            return
        }

        guard gain != 1.0 else { return }

        // An app with no Core Audio process object yet (e.g. one the user forced to
        // Include before it has opened an audio stream) has nothing to tap. Keep the gain
        // so the slider shows it; `AppDelegate` re-applies the saved gain every time the
        // app list is recomputed, which happens once a process object appears.
        guard memberPIDs.contains(where: { (try? Self.translatePIDToProcessObjectID(pid: $0)) != nil }) else {
            logger.debug("'\(groupKey)' has no Core Audio process object yet; gain \(gain) kept, tap deferred")
            return
        }

        guard let tap = createTap(groupKey: groupKey, memberPIDs: memberPIDs) else { return }
        tap.targetGain.value = gain
        activeTaps[groupKey] = tap
        orderedGroupKeys.append(groupKey)
        rebuildAggregateAndIOProc()
    }

    /// Reconciles active taps against `AudioProcessMonitor.apps`. Called whenever
    /// that published list changes. Tears down (and forgets) taps for groups that
    /// are no longer present at all -- i.e. the app quit entirely -- and, for
    /// groups still present but whose live member PIDs have drifted (a helper
    /// process started or exited), recreates that one tap against the new PID
    /// list, since a tap's process list is fixed at creation time.
    func syncActiveGroups(_ apps: [SoundProducingApp]) {
        let presentKeys = Set(apps.map(\.id))

        // Forget in-memory gains for groups that left the list (app quit, or the user
        // excluded it). The saved volume lives in settings; it is re-applied if the app
        // comes back, so a stale entry must not make the slider claim a gain with no tap.
        for key in gains.keys where !presentKeys.contains(key) {
            gains.removeValue(forKey: key)
            cancelUnityRelease(forGroupKey: key)
        }

        guard !activeTaps.isEmpty else { return }

        let membersByKey = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0.memberPIDs) })

        var needsRebuild = false

        for key in orderedGroupKeys where !presentKeys.contains(key) {
            if let tap = activeTaps.removeValue(forKey: key) {
                cancelUnityRelease(forGroupKey: key)
                logger.info("'\(key)' no longer present; destroying its tap")
                destroyTap(tap)
                needsRebuild = true
            }
        }
        orderedGroupKeys.removeAll { !presentKeys.contains($0) }

        for key in orderedGroupKeys {
            guard let members = membersByKey[key], let tap = activeTaps[key], tap.memberPIDs != members else { continue }
            logger.info("'\(key)' member PIDs changed (\(tap.memberPIDs.sorted()) -> \(members.sorted())); recreating its tap")
            recreateTap(groupKey: key, memberPIDs: members)
            needsRebuild = true
        }

        if needsRebuild {
            rebuildAggregateAndIOProc()
        }
    }

    // MARK: - Unity release

    private func scheduleUnityRelease(forGroupKey groupKey: String) {
        unityReleaseTasks[groupKey]?.cancel()
        unityReleaseTasks[groupKey] = Task { [weak self] in
            try? await Task.sleep(for: Self.unityReleaseDelay)
            guard !Task.isCancelled, let self else { return }
            self.releaseTapAtUnity(forGroupKey: groupKey)
        }
    }

    private func cancelUnityRelease(forGroupKey groupKey: String) {
        unityReleaseTasks.removeValue(forKey: groupKey)?.cancel()
    }

    /// Destroys a group's tap once its gain has settled back at unity, restoring
    /// the app's normal unmuted output. A later move away from 1.0 simply creates
    /// a fresh tap (see `setGain`). The aggregate is torn down before the tap it
    /// references is destroyed, then rebuilt for whatever taps remain.
    private func releaseTapAtUnity(forGroupKey groupKey: String) {
        unityReleaseTasks[groupKey] = nil
        guard gain(forGroupKey: groupKey) == 1.0, let tap = activeTaps[groupKey] else { return }

        logger.info("'\(groupKey)' back at unity gain; destroying its tap to restore direct output")
        tearDownAggregateAndIOProc()
        activeTaps.removeValue(forKey: groupKey)
        orderedGroupKeys.removeAll { $0 == groupKey }
        destroyTap(tap)
        rebuildAggregateAndIOProc()
    }

    // MARK: - Tap creation/teardown

    private func createTap(groupKey: String, memberPIDs: Set<pid_t>, reuseGain: AtomicFloat? = nil) -> ActiveTap? {
        guard !memberPIDs.isEmpty else {
            logger.error("Refusing to create a tap for '\(groupKey)': no member PIDs")
            return nil
        }

        var processObjectIDs: [AudioObjectID] = []
        for pid in memberPIDs.sorted() {
            do {
                processObjectIDs.append(try Self.translatePIDToProcessObjectID(pid: pid))
            } catch {
                logger.error("Failed to translate PID \(pid) to a Core Audio process object for '\(groupKey)': \(error.localizedDescription)")
            }
        }
        guard !processObjectIDs.isEmpty else {
            logger.error("Refusing to create a tap for '\(groupKey)': no PID resolved to a Core Audio process object")
            return nil
        }

        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        description.uuid = UUID()
        description.muteBehavior = .mutedWhenTapped
        // Only visible to this process (and cleaned up by the HAL if we crash),
        // matching Apple's tap sample and insidegui/AudioCap.
        description.isPrivate = true

        var tapObjectID = AudioObjectID(kAudioObjectUnknown)
        let createStatus = AudioHardwareCreateProcessTap(description, &tapObjectID)
        guard createStatus == noErr else {
            logger.error("AudioHardwareCreateProcessTap failed for '\(groupKey)': \(createStatus)")
            return nil
        }

        var rampCoefficient = Self.defaultRampCoefficient
        if let asbd = try? Self.readTapStreamDescription(tapObjectID: tapObjectID), asbd.mSampleRate > 0 {
            logger.info("Tap #\(tapObjectID) for '\(groupKey)' format: \(asbd.mSampleRate) Hz, \(asbd.mChannelsPerFrame) ch, flags \(asbd.mFormatFlags) (non-interleaved: \(asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0))")
            rampCoefficient = 1 - expf(-1 / (Float(asbd.mSampleRate) * Self.rampDurationSeconds))
            if asbd.mFormatFlags & kAudioFormatFlagIsFloat == 0 {
                logger.error("Tap for '\(groupKey)' reported a non-Float32 format (flags \(asbd.mFormatFlags)); mixing assumes Float32 samples and may produce incorrect output for this app")
            }
        } else {
            logger.error("Could not read tap stream format for '\(groupKey)'; using a default ramp timing")
        }

        logger.info("Created process tap #\(tapObjectID) for '\(groupKey)' covering \(processObjectIDs.count) process object(s)")

        return ActiveTap(
            tapObjectID: tapObjectID,
            tapUUID: description.uuid,
            memberPIDs: memberPIDs,
            targetGain: reuseGain ?? AtomicFloat(1.0),
            rampCoefficient: rampCoefficient
        )
    }

    /// A tap's process list is fixed for its lifetime, so picking up new/departed
    /// helper PIDs for an already-tapped group requires destroying and recreating
    /// its tap. The group's current/target gain is carried over to the new tap so
    /// the user's slider position isn't disturbed by the recreation.
    private func recreateTap(groupKey: String, memberPIDs: Set<pid_t>) {
        guard let old = activeTaps[groupKey] else { return }
        destroyTap(old)

        guard let recreated = createTap(groupKey: groupKey, memberPIDs: memberPIDs, reuseGain: old.targetGain) else {
            activeTaps.removeValue(forKey: groupKey)
            orderedGroupKeys.removeAll { $0 == groupKey }
            return
        }
        activeTaps[groupKey] = recreated
    }

    private func destroyTap(_ tap: ActiveTap) {
        let status = AudioHardwareDestroyProcessTap(tap.tapObjectID)
        if status != noErr {
            logger.error("AudioHardwareDestroyProcessTap failed for tap #\(tap.tapObjectID): \(status)")
        }
    }

    // MARK: - Aggregate device + IOProc

    /// Tears down and, if there's at least one active tap, rebuilds the mixing
    /// aggregate device and its IOProc against the current set of active taps and
    /// the current default output device. Called after any change to tap
    /// membership (add/remove/recreate) or when the default output device itself
    /// changes.
    private func rebuildAggregateAndIOProc() {
        tearDownAggregateAndIOProc()

        guard !activeTaps.isEmpty else { return }

        guard let outputDeviceID = try? Self.readDefaultOutputDevice(),
              let outputUID = try? Self.readDeviceUID(of: outputDeviceID) else {
            logger.error("Could not resolve the default output device; mixer aggregate device not (re)built")
            return
        }

        var tapDictionaries: [[String: Any]] = []
        var slots: [MixerTapSlot] = []
        for groupKey in orderedGroupKeys {
            guard let tap = activeTaps[groupKey] else { continue }
            tapDictionaries.append([
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: tap.tapUUID.uuidString,
            ])
            slots.append(
                MixerTapSlot(
                    groupKey: groupKey,
                    targetGain: tap.targetGain,
                    rampCoefficient: tap.rampCoefficient
                )
            )
        }
        guard !tapDictionaries.isEmpty else { return }

        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "TurtleSonic Mixer",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID]
            ],
            kAudioAggregateDeviceTapListKey: tapDictionaries,
        ]

        var newAggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
        let createStatus = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &newAggregateDeviceID)
        guard createStatus == noErr else {
            logger.error("AudioHardwareCreateAggregateDevice failed: \(createStatus)")
            return
        }
        aggregateDeviceID = newAggregateDeviceID

        var newIOProcID: AudioDeviceIOProcID?
        // `@Sendable` keeps this closure nonisolated: without it, a closure formed
        // inside this @MainActor method would inherit main-actor isolation even
        // though Core Audio invokes it on `ioQueue`.
        let ioSlots = slots
        let ioBlock: AudioDeviceIOBlock = { @Sendable _, inInputData, _, outOutputData, _ in
            Self.mix(slots: ioSlots, input: inInputData, output: outOutputData)
        }
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&newIOProcID, aggregateDeviceID, ioQueue, ioBlock)
        guard ioStatus == noErr, let procID = newIOProcID else {
            logger.error("AudioDeviceCreateIOProcIDWithBlock failed: \(ioStatus)")
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
            return
        }
        ioProcID = procID

        let startStatus = AudioDeviceStart(aggregateDeviceID, procID)
        if startStatus != noErr {
            logger.error("AudioDeviceStart failed: \(startStatus)")
        } else {
            let inputStreams = Self.streamCount(of: aggregateDeviceID, scope: kAudioObjectPropertyScopeInput)
            let outputStreams = Self.streamCount(of: aggregateDeviceID, scope: kAudioObjectPropertyScopeOutput)
            logger.info("Mixer aggregate device #\(aggregateDeviceID) started with \(slots.count) active tap(s) (input streams: \(inputStreams), output streams: \(outputStreams))")
        }
    }

    private func tearDownAggregateAndIOProc() {
        guard aggregateDeviceID != AudioObjectID(kAudioObjectUnknown) else { return }

        if let procID = ioProcID {
            let stopStatus = AudioDeviceStop(aggregateDeviceID, procID)
            if stopStatus != noErr {
                logger.error("AudioDeviceStop failed: \(stopStatus)")
            }
            let destroyProcStatus = AudioDeviceDestroyIOProcID(aggregateDeviceID, procID)
            if destroyProcStatus != noErr {
                logger.error("AudioDeviceDestroyIOProcID failed: \(destroyProcStatus)")
            }
            ioProcID = nil
        }

        let destroyStatus = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
        if destroyStatus != noErr {
            logger.error("AudioHardwareDestroyAggregateDevice failed: \(destroyStatus)")
        }
        aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
    }

    // MARK: - Real-time mixing

    /// Runs on Core Audio's real-time IOProc thread (see `ioQueue`) -- `nonisolated`
    /// and taking only Sendable, by-value-captured state so it never touches
    /// MainActor-isolated storage. `slots` is a fixed snapshot captured when this
    /// particular IOProc was built (see `rebuildAggregateAndIOProc`); each slot's
    /// `targetGain` is a lock-protected box that the MainActor can still update
    /// live (via `setGain`) without requiring a rebuild.
    nonisolated private static func mix(
        slots: [MixerTapSlot],
        input inputPointer: UnsafePointer<AudioBufferList>,
        output outputPointer: UnsafeMutablePointer<AudioBufferList>
    ) {
        let inputList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputPointer))
        let outputList = UnsafeMutableAudioBufferListPointer(outputPointer)

        for buffer in outputList where buffer.mData != nil {
            memset(buffer.mData, 0, Int(buffer.mDataByteSize))
        }

        // Buffer index -> tap mapping assumption: see the file header note. Tap
        // streams are the trailing input buffers; anything before them belongs to
        // the output sub-device's own hardware inputs.
        let tapBufferBase = max(0, inputList.count - slots.count)
        for (index, slot) in slots.enumerated() {
            let bufferIndex = tapBufferBase + index
            guard bufferIndex < inputList.count else { break }
            let inBuffer = inputList[bufferIndex]
            guard let inRaw = inBuffer.mData, inBuffer.mNumberChannels > 0 else { continue }
            let inChannels = Int(inBuffer.mNumberChannels)
            let inFrames = Int(inBuffer.mDataByteSize) / (inChannels * MemoryLayout<Float32>.size)
            guard inFrames > 0 else { continue }
            let inSamples = inRaw.assumingMemoryBound(to: Float32.self)

            let target = slot.targetGain.value
            var ramped = slot.rampedGain

            withUnsafeTemporaryAllocation(of: Float32.self, capacity: inFrames) { rampedGainPerFrame in
                for frame in 0..<inFrames {
                    ramped += (target - ramped) * slot.rampCoefficient
                    rampedGainPerFrame[frame] = ramped
                }

                for outBuffer in outputList {
                    guard let outRaw = outBuffer.mData, outBuffer.mNumberChannels > 0 else { continue }
                    let outChannels = Int(outBuffer.mNumberChannels)
                    let outFrames = Int(outBuffer.mDataByteSize) / (outChannels * MemoryLayout<Float32>.size)
                    let frames = min(inFrames, outFrames)
                    guard frames > 0 else { continue }
                    let outSamples = outRaw.assumingMemoryBound(to: Float32.self)

                    for frame in 0..<frames {
                        let gain = rampedGainPerFrame[frame]
                        let inBase = frame * inChannels
                        let outBase = frame * outChannels
                        if inChannels == outChannels {
                            for channel in 0..<outChannels {
                                outSamples[outBase + channel] += inSamples[inBase + channel] * gain
                            }
                        } else if outChannels == 1 {
                            var sum: Float32 = 0
                            for channel in 0..<inChannels { sum += inSamples[inBase + channel] }
                            outSamples[outBase] += (sum / Float32(inChannels)) * gain
                        } else {
                            for channel in 0..<outChannels {
                                outSamples[outBase + channel] += inSamples[inBase + (channel % inChannels)] * gain
                            }
                        }
                    }
                }
            }

            slot.rampedGain = ramped
        }
    }

    // MARK: - Low-level Core Audio helpers

    private enum CoreAudioError: Error, LocalizedError {
        case osStatus(String, OSStatus)

        var errorDescription: String? {
            switch self {
            case let .osStatus(context, status):
                return "\(context) failed with OSStatus \(status)"
            }
        }
    }

    private static func translatePIDToProcessObjectID(pid: pid_t) throws -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var qualifierPID = pid
        var objectID = AudioObjectID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            UInt32(MemoryLayout<pid_t>.size),
            &qualifierPID,
            &dataSize,
            &objectID
        )
        guard status == noErr else {
            throw CoreAudioError.osStatus("TranslatePIDToProcessObject", status)
        }
        guard objectID != AudioObjectID(kAudioObjectUnknown) else {
            throw CoreAudioError.osStatus("TranslatePIDToProcessObject(no process object for pid \(pid))", status)
        }
        return objectID
    }

    private static func readDefaultOutputDevice() throws -> AudioObjectID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceID)
        guard status == noErr else {
            throw CoreAudioError.osStatus("DefaultOutputDevice", status)
        }
        return deviceID
    }

    private static func readDeviceUID(of deviceID: AudioObjectID) throws -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        // `Unmanaged<CFString>` (rather than a plain `CFString` var) is used here
        // deliberately: Core Audio's "Get" rule hands back a +1-retained CFString,
        // and writing that raw pointer through `&someCFStringVar` would bypass
        // ARC's bookkeeping for that retain. `takeRetainedValue()` below transfers
        // that retain to Swift/ARC correctly, balanced and leak-free.
        var uid: Unmanaged<CFString>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &uid)
        guard status == noErr, let uid else {
            throw CoreAudioError.osStatus("DeviceUID", status)
        }
        return uid.takeRetainedValue() as String
    }

    private static func streamCount(of deviceID: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr else { return -1 }
        return Int(dataSize) / MemoryLayout<AudioObjectID>.size
    }

    private static func readTapStreamDescription(tapObjectID: AudioObjectID) throws -> AudioStreamBasicDescription {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var dataSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(tapObjectID, &address, 0, nil, &dataSize, &asbd)
        guard status == noErr else {
            throw CoreAudioError.osStatus("TapFormat", status)
        }
        return asbd
    }
}

/// Thread-safe box for a single `Float`, written from the main actor (when the
/// user moves a slider) and read from Core Audio's real-time IOProc thread.
/// `OSAllocatedUnfairLock` (macOS 13+) is a lightweight, OS-provided lock; the
/// critical section here is a single scalar read/write, bounded and short enough
/// to be acceptable to take from a real-time audio callback.
nonisolated final class AtomicFloat: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Float>

    init(_ initialValue: Float) {
        lock = OSAllocatedUnfairLock(initialState: initialValue)
    }

    var value: Float {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
}

/// A single active tap's state as captured for one particular mixing IOProc.
/// `rampedGain` is a reference-type (class) field deliberately: it is real-time
/// -callback-thread-only state that must persist across successive IO cycles
/// (each cycle only advances it toward `targetGain.value` by one ramp step), and
/// since Core Audio guarantees a device's IOBlock is invoked serially, mutating it
/// here without additional synchronization is safe even though the compiler can't
/// prove it -- hence `@unchecked Sendable`.
nonisolated private final class MixerTapSlot: @unchecked Sendable {
    let groupKey: String
    let targetGain: AtomicFloat
    let rampCoefficient: Float
    /// Seeded from the current target gain (not a hardcoded 1.0) so that a
    /// structural rebuild (another app's tap added/removed, or the output device
    /// changed) never causes an already-adjusted app's gain to audibly jump back
    /// toward unity before ramping to where it already was.
    var rampedGain: Float

    init(groupKey: String, targetGain: AtomicFloat, rampCoefficient: Float) {
        self.groupKey = groupKey
        self.targetGain = targetGain
        self.rampCoefficient = rampCoefficient
        self.rampedGain = targetGain.value
    }
}
