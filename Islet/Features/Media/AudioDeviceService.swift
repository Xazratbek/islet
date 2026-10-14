import AudioToolbox
import CoreAudio
import Observation

struct AudioDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let name: String
    let transport: UInt32

    var symbol: String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return SymbolPicker.first("airpods.max", "airpodsmax", "headphones") }
        if lower.contains("airpods pro") { return SymbolPicker.first("airpods.pro", "airpodspro", "airpods") }
        if lower.contains("airpods") { return SymbolPicker.first("airpods", "headphones") }
        if lower.contains("beats") { return SymbolPicker.first("beats.headphones", "headphones") }
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return "headphones"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplay.audio"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return "tv"
        case kAudioDeviceTransportTypeUSB:
            return "hifispeaker.fill"
        case kAudioDeviceTransportTypeBuiltIn:
            return lower.contains("headphone") ? "headphones" : "laptopcomputer"
        default:
            return "speaker.wave.2.fill"
        }
    }
}

/// CoreAudio output devices, default-device switching, and output volume/mute.
@MainActor
@Observable
final class AudioDeviceService {
    private(set) var outputDevices: [AudioDevice] = []
    private(set) var defaultOutputID: AudioDeviceID = 0
    private(set) var volume: Float = 0
    private(set) var isMuted = false

    /// Fires when volume/mute changes on the current output device.
    @ObservationIgnored var onVolumeChange: ((Float, Bool) -> Void)?
    @ObservationIgnored private var observedDeviceID: AudioDeviceID = 0
    @ObservationIgnored private var suppressCallbacksUntil = Date.distantPast
    @ObservationIgnored private var deviceListener: AudioObjectPropertyListenerBlock?

    var defaultDevice: AudioDevice? {
        outputDevices.first { $0.id == defaultOutputID }
    }

    func start() {
        refreshDevices()
        refreshDefaultDevice()
        suppressCallbacksUntil = Date().addingTimeInterval(1.5)

        var devicesAddress = Self.address(kAudioHardwarePropertyDevices)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devicesAddress, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refreshDevices() }
        }
        var defaultAddress = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultAddress, .main) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.suppressCallbacksUntil = Date().addingTimeInterval(1)
                self.refreshDefaultDevice()
            }
        }
    }

    // MARK: - Devices

    private func refreshDevices() {
        var address = Self.address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return }

        outputDevices = ids.compactMap { id in
            guard Self.hasOutputStreams(id), let name = Self.name(of: id) else { return nil }
            return AudioDevice(id: id, name: name, transport: Self.transport(of: id))
        }
    }

    private func refreshDefaultDevice() {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr else { return }
        defaultOutputID = id
        observeVolume(of: id)
        readVolume()
    }

    func setDefaultOutput(_ device: AudioDevice) {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = device.id
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id)
    }

    // MARK: - Volume

    private func observeVolume(of id: AudioDeviceID) {
        if observedDeviceID != 0, let listener = deviceListener {
            var volumeAddress = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
            var muteAddress = Self.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &volumeAddress, .main, listener)
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &muteAddress, .main, listener)
        }
        observedDeviceID = id
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.readVolume()
                if Date() > self.suppressCallbacksUntil {
                    self.onVolumeChange?(self.volume, self.isMuted)
                }
            }
        }
        deviceListener = listener
        var volumeAddress = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
        var muteAddress = Self.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        AudioObjectAddPropertyListenerBlock(id, &volumeAddress, .main, listener)
        AudioObjectAddPropertyListenerBlock(id, &muteAddress, .main, listener)
    }

    private func readVolume() {
        let id = defaultOutputID
        var address = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr {
            volume = value
        }
        var muteAddress = Self.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        var mute = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(id, &muteAddress, 0, nil, &size, &mute) == noErr {
            isMuted = mute != 0
        }
    }

    func setVolume(_ newValue: Float) {
        let clamped = min(max(newValue, 0), 1)
        var address = Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioDevicePropertyScopeOutput)
        var value = Float32(clamped)
        AudioObjectSetPropertyData(defaultOutputID, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        volume = clamped
        if clamped > 0 && isMuted { setMuted(false) }
    }

    func setMuted(_ muted: Bool) {
        var address = Self.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)
        var value = UInt32(muted ? 1 : 0)
        AudioObjectSetPropertyData(defaultOutputID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        isMuted = muted
    }

    // MARK: - Helpers

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func hasOutputStreams(_ id: AudioDeviceID) -> Bool {
        var address = address(kAudioDevicePropertyStreams, scope: kAudioDevicePropertyScopeOutput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func name(of id: AudioDeviceID) -> String? {
        var address = address(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr,
              let value = name?.takeRetainedValue() else { return nil }
        return value as String
    }

    private static func transport(of id: AudioDeviceID) -> UInt32 {
        var address = address(kAudioDevicePropertyTransportType)
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
        return value
    }
}
