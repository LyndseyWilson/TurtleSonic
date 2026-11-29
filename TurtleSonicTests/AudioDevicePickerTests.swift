import Testing

struct AudioDevicePickerTests {

    private func device(
        _ name: String,
        uid: String? = nil,
        out: Int = 0,
        in input: Int = 0,
        hidden: Bool = false,
        defaultOut: Bool = true,
        defaultIn: Bool = true
    ) -> AudioDeviceInfo {
        AudioDeviceInfo(
            objectID: 1,
            uid: uid ?? name,
            name: name,
            outputChannels: out,
            inputChannels: input,
            isHidden: hidden,
            canBeDefaultOutput: defaultOut,
            canBeDefaultInput: defaultIn
        )
    }

    @Test func devicesThatCannotBeDefaultAreLeftOut() {
        // Like "Microsoft Teams Audio": has channels both ways, allowed as neither default.
        let devices = [
            device("Teams Loopback", out: 1, in: 1, defaultOut: false, defaultIn: false),
            device("Speakers", out: 2),
            device("Mic", in: 2),
        ]
        #expect(AudioDevicePicker.options(from: devices, direction: .output).map(\.title) == ["Speakers"])
        #expect(AudioDevicePicker.options(from: devices, direction: .input).map(\.title) == ["Mic"])
    }

    @Test func defaultPermissionIsCheckedPerDirection() {
        let devices = [device("Half Device", out: 2, in: 2, defaultOut: true, defaultIn: false)]
        #expect(AudioDevicePicker.options(from: devices, direction: .output).map(\.title) == ["Half Device"])
        #expect(AudioDevicePicker.options(from: devices, direction: .input).isEmpty)
    }

    @Test func outputListKeepsOnlyDevicesWithOutputChannels() {
        let devices = [
            device("Speakers", out: 2),
            device("Mic", in: 2),
            device("Headset", out: 2, in: 1),
        ]
        let titles = AudioDevicePicker.options(from: devices, direction: .output).map(\.title)
        #expect(titles == ["Headset", "Speakers"])
    }

    @Test func inputListKeepsOnlyDevicesWithInputChannels() {
        let devices = [
            device("Speakers", out: 2),
            device("Mic", in: 2),
            device("Headset", out: 2, in: 1),
        ]
        let titles = AudioDevicePicker.options(from: devices, direction: .input).map(\.title)
        #expect(titles == ["Headset", "Mic"])
    }

    @Test func hiddenAndUnidentifiedDevicesAreLeftOut() {
        let devices = [
            device("Hidden", out: 2, hidden: true),
            device("No UID", uid: "", out: 2),
            device("Visible", out: 2),
        ]
        let titles = AudioDevicePicker.options(from: devices, direction: .output).map(\.title)
        #expect(titles == ["Visible"])
    }

    @Test func sortsByNameNumericallyAndIgnoringCase() {
        let devices = [
            device("zeta", out: 2),
            device("Device 10", out: 2),
            device("Device 2", out: 2),
            device("Alpha", out: 2),
        ]
        let titles = AudioDevicePicker.options(from: devices, direction: .output).map(\.title)
        #expect(titles == ["Alpha", "Device 2", "Device 10", "zeta"])
    }

    @Test func duplicateNamesAreNumberedInUIDOrder() {
        let devices = [
            device("LG ULTRAWIDE", uid: "B", out: 2),
            device("LG ULTRAWIDE", uid: "A", out: 2),
            device("LG ULTRAWIDE", uid: "C", out: 2),
        ]
        let options = AudioDevicePicker.options(from: devices, direction: .output)
        #expect(options.map(\.title) == ["LG ULTRAWIDE", "LG ULTRAWIDE (2)", "LG ULTRAWIDE (3)"])
        #expect(options.map(\.id) == ["A", "B", "C"])
    }

    @Test func emptyInputGivesEmptyList() {
        #expect(AudioDevicePicker.options(from: [], direction: .input).isEmpty)
    }
}
