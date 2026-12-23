import CoreAudio
import Foundation

/// Keeps an AirPods CoreAudio input device warm for <100ms mic startup by attaching a silent
/// dummy IOProc with `kAudioDevicePropertyIOProcStreamUsage` zeroed out for every input and output stream.
final class InputKeeper: @unchecked Sendable {
    /// Experimental, off by default. Toggled from Options > Diagnostics.
    static let lowPowerHoldKey = "Airband.experimental.lowPowerMicHold"

    private let lock = NSLock()
    private let listenerQueue = DispatchQueue(label: "com.nicolasaustin.airband-local.inputKeeper", qos: .utility)

    private var heldDeviceID: AudioDeviceID = 0
    private var ioProcID: AudioDeviceIOProcID?
    private var aliveListener: CoreAudioListenerToken?
    private var holdGeneration: UInt64 = 0

    var onDeviceDied: (@Sendable (AudioDeviceID) -> Void)?

    var isHolding: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ioProcID != nil && heldDeviceID != 0
    }

    var currentHeldDeviceID: AudioDeviceID {
        lock.lock()
        defer { lock.unlock() }
        return heldDeviceID
    }

    @discardableResult
    func startHolding(inputDeviceID: AudioDeviceID) -> Bool {
        lock.lock()
        if heldDeviceID == inputDeviceID && ioProcID != nil {
            lock.unlock()
            return true
        }
        lock.unlock()

        stopHolding()

        guard inputDeviceID != 0 else { return false }

        var procID: AudioDeviceIOProcID?
        let createStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, inputDeviceID, nil) { _, _, _, _, _ in
            // Intentional no-op: all streams are disabled via IOProcStreamUsage.
        }
        guard createStatus == noErr, let validProcID = procID else {
            EventLog.shared.log("InputKeeper: AudioDeviceCreateIOProcIDWithBlock failed on device \(inputDeviceID) (\(createStatus))")
            return false
        }

        // Disable all input and output streams on this IOProc so we hold the transport warm without pulling audio buffers.
        guard disableAllStreams(deviceID: inputDeviceID, procID: validProcID, scope: kAudioDevicePropertyScopeInput),
              disableAllStreams(deviceID: inputDeviceID, procID: validProcID, scope: kAudioDevicePropertyScopeOutput)
        else {
            _ = AudioDeviceDestroyIOProcID(inputDeviceID, validProcID)
            return false
        }

        if UserDefaults.standard.bool(forKey: InputKeeper.lowPowerHoldKey) {
            enlargeIOBuffer(deviceID: inputDeviceID)
        }

        let startStatus = AudioDeviceStart(inputDeviceID, validProcID)
        guard startStatus == noErr else {
            EventLog.shared.log("InputKeeper: AudioDeviceStart failed on device \(inputDeviceID) (\(startStatus))")
            _ = AudioDeviceDestroyIOProcID(inputDeviceID, validProcID)
            return false
        }

        let generation: UInt64 = lock.withLock {
            holdGeneration &+= 1
            heldDeviceID = inputDeviceID
            ioProcID = validProcID
            return holdGeneration
        }

        let aliveAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let token = CoreAudioBluetoothHardware.shared.addPropertyListener(
            objectID: inputDeviceID,
            address: aliveAddress,
            queue: listenerQueue
        ) { [weak self] in
            guard let self else { return }
            guard self.isCurrentlyHolding(deviceID: inputDeviceID, generation: generation) else { return }
            if !CoreAudioBluetoothHardware.shared.isAlive(inputDeviceID) {
                EventLog.shared.log("InputKeeper: device \(inputDeviceID) died; releasing hold")
                self.stopHolding()
                self.onDeviceDied?(inputDeviceID)
            }
        }

        let stillActive: Bool = lock.withLock {
            guard holdGeneration == generation, heldDeviceID == inputDeviceID else { return false }
            aliveListener = token
            return true
        }
        if !stillActive {
            token?.invalidate()
        }

        EventLog.shared.log("InputKeeper: holding input device \(inputDeviceID) with zero-stream IOProc")
        return true
    }

    func stopHolding() {
        lock.lock()
        let deviceID = heldDeviceID
        let procID = ioProcID
        let token = aliveListener
        holdGeneration &+= 1
        heldDeviceID = 0
        ioProcID = nil
        aliveListener = nil
        lock.unlock()

        token?.invalidate()

        if let procID, deviceID != 0 {
            _ = AudioDeviceStop(deviceID, procID)
            _ = AudioDeviceDestroyIOProcID(deviceID, procID)
            EventLog.shared.log("InputKeeper: released input device \(deviceID)")
        }
    }

    private func isCurrentlyHolding(deviceID: AudioDeviceID, generation: UInt64) -> Bool {
        lock.withLock {
            heldDeviceID == deviceID && holdGeneration == generation && ioProcID != nil
        }
    }

    deinit {
        stopHolding()
    }

    /// The no-op IOProc still wakes an audio thread once per IO buffer, around 50 to 100 times a
    /// second at the default 512 frames. Nothing here reads audio, so ask for the largest buffer
    /// the device allows, up to about 60 ms, and wake a few times less often. The size is per
    /// process: other apps keep their own buffer and their own mic latency. Best effort.
    private func enlargeIOBuffer(deviceID: AudioDeviceID) {
        var sizeAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rangeAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSizeRange,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rateAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        var current: UInt32 = 0
        var currentSize = UInt32(MemoryLayout<UInt32>.size)
        var range = AudioValueRange()
        var rangeSize = UInt32(MemoryLayout<AudioValueRange>.size)
        var rate: Float64 = 0
        var rateSize = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(deviceID, &sizeAddr, 0, nil, &currentSize, &current) == noErr,
              AudioObjectGetPropertyData(deviceID, &rangeAddr, 0, nil, &rangeSize, &range) == noErr,
              AudioObjectGetPropertyData(deviceID, &rateAddr, 0, nil, &rateSize, &rate) == noErr,
              rate > 0, range.mMaximum > 0
        else { return }

        var wanted = UInt32(min(range.mMaximum, rate * 0.06))
        guard wanted > current else { return }
        let status = AudioObjectSetPropertyData(
            deviceID, &sizeAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &wanted
        )
        if status == noErr {
            EventLog.shared.log("InputKeeper: IO buffer \(current) -> \(wanted) frames on device \(deviceID)")
        }
    }

    private func disableAllStreams(
        deviceID: AudioDeviceID,
        procID: AudioDeviceIOProcID,
        scope: AudioObjectPropertyScope
    ) -> Bool {
        var streamsAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamsSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(deviceID, &streamsAddr, 0, nil, &streamsSize)
        guard sizeStatus == noErr else {
            // Some scopes may legitimately have no streams property; treat empty as fine.
            return true
        }
        let streamCount = Int(streamsSize) / MemoryLayout<AudioStreamID>.size
        guard streamCount > 0 else { return true }

        // Layout of AudioHardwareIOProcStreamUsage:
        // offset 0: mIOProc (UnsafeMutableRawPointer, 8 bytes)
        // offset 8: mNumberStreams (UInt32, 4 bytes)
        // offset 12: mStreamIsOn[mNumberStreams] (UInt32[N], 4 * N bytes)
        let headerSize = MemoryLayout<UnsafeMutableRawPointer>.size + MemoryLayout<UInt32>.size
        let totalSize = headerSize + streamCount * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: totalSize,
            alignment: MemoryLayout<UnsafeMutableRawPointer>.alignment
        )
        defer { raw.deallocate() }

        // Zero-fill entire buffer (so every mStreamIsOn[i] = 0)
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: totalSize)
        raw.storeBytes(of: procID, toByteOffset: 0, as: AudioDeviceIOProcID.self)
        raw.storeBytes(of: UInt32(streamCount), toByteOffset: MemoryLayout<UnsafeMutableRawPointer>.size, as: UInt32.self)

        var usageAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIOProcStreamUsage,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectSetPropertyData(deviceID, &usageAddr, 0, nil, UInt32(totalSize), raw)
        if status != noErr {
            EventLog.shared.log(
                "InputKeeper: AudioObjectSetPropertyData(kAudioDevicePropertyIOProcStreamUsage, scope=\(scope)) failed on device \(deviceID) (\(status))"
            )
            return false
        }
        return true
    }
}
