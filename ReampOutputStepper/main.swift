import Foundation
import CoreAudio
import AudioToolbox

// MARK: - User constants

let targetDeviceName: String = "Element24"
let secondsToWaitBetweenSteps: TimeInterval = (3 * 60) + 36
let stepDecibels: Float32 = 1.0

// Optional: stop after a certain number of bumps
// Set to nil to run forever
let maximumStepCount: Int? = nil

// MARK: - CoreAudio helpers

enum CoreAudioError: Error, CustomStringConvertible {
  case osStatus(OSStatus, String)
  case deviceNotFound(String)
  case noOutputChannels(String)
  case volumeControlUnavailable(String)

  var description: String {
    switch self {
      case let .osStatus(status, context):
        return "\(context) failed with OSStatus \(status)"
      case let .deviceNotFound(name):
        return "Audio device not found: \(name)"
      case let .noOutputChannels(name):
        return "Device has no output channels: \(name)"
      case let .volumeControlUnavailable(name):
        return "Device does not expose an output master volume control: \(name)"
    }
  }
}

@inline(__always)
func throwIfError(_ status: OSStatus, _ context: String) throws {
  if status != noErr {
    throw CoreAudioError.osStatus(status, context)
  }
}

func getAllDeviceIds() throws -> [AudioDeviceID] {
  var address = AudioObjectPropertyAddress(
    mSelector: kAudioHardwarePropertyDevices,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
  )

  var dataSize: UInt32 = 0
  try throwIfError(
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize),
    "AudioObjectGetPropertyDataSize(kAudioHardwarePropertyDevices)"
  )

  let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
  var deviceIds = [AudioDeviceID](repeating: 0, count: deviceCount)

  try deviceIds.withUnsafeMutableBytes { rawBuffer in
    var mutableSize = dataSize
    try throwIfError(
      AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &mutableSize, rawBuffer.baseAddress!),
      "AudioObjectGetPropertyData(kAudioHardwarePropertyDevices)"
    )
  }

  return deviceIds
}

func getDeviceName(deviceId: AudioDeviceID) throws -> String {
  var address = AudioObjectPropertyAddress(
    mSelector: kAudioObjectPropertyName,
    mScope: kAudioObjectPropertyScopeGlobal,
    mElement: kAudioObjectPropertyElementMain
  )

  var unmanagedName: Unmanaged<CFString>?
  var dataSize: UInt32 = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)

  try throwIfError(
    AudioObjectGetPropertyData(deviceId, &address, 0, nil, &dataSize, &unmanagedName),
    "AudioObjectGetPropertyData(kAudioObjectPropertyName)"
  )

  guard let unmanagedName else {
    return "Unknown Device"
  }

  return unmanagedName.takeUnretainedValue() as String
}

func getTotalOutputChannelCount(deviceId: AudioDeviceID) throws -> Int {
  var address = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyStreamConfiguration,
    mScope: kAudioDevicePropertyScopeOutput,
    mElement: kAudioObjectPropertyElementMain
  )

  var dataSize: UInt32 = 0
  try throwIfError(
    AudioObjectGetPropertyDataSize(deviceId, &address, 0, nil, &dataSize),
    "AudioObjectGetPropertyDataSize(kAudioDevicePropertyStreamConfiguration)"
  )

  let rawPointer = UnsafeMutableRawPointer.allocate(
    byteCount: Int(dataSize),
    alignment: MemoryLayout<AudioBufferList>.alignment
  )
  defer { rawPointer.deallocate() }

  try throwIfError(
    AudioObjectGetPropertyData(deviceId, &address, 0, nil, &dataSize, rawPointer),
    "AudioObjectGetPropertyData(kAudioDevicePropertyStreamConfiguration)"
  )

  let audioBufferListPointer = rawPointer.bindMemory(to: AudioBufferList.self, capacity: 1)
  let mutableAudioBufferListPointer = UnsafeMutableAudioBufferListPointer(audioBufferListPointer)

  var channelCount = 0
  for audioBuffer in mutableAudioBufferListPointer {
    channelCount += Int(audioBuffer.mNumberChannels)
  }

  return channelCount
}

func audioObjectHasProperty(objectId: AudioObjectID, address: inout AudioObjectPropertyAddress) -> Bool {
  AudioObjectHasProperty(objectId, &address)
}

func getFloat32Property(
  objectId: AudioObjectID,
  address: inout AudioObjectPropertyAddress
) throws -> Float32 {
  var value: Float32 = 0
  var size: UInt32 = UInt32(MemoryLayout<Float32>.size)
  try throwIfError(
    AudioObjectGetPropertyData(objectId, &address, 0, nil, &size, &value),
    "AudioObjectGetPropertyData(Float32 selector \(address.mSelector))"
  )
  return value
}

func setFloat32Property(
  objectId: AudioObjectID,
  address: inout AudioObjectPropertyAddress,
  value: Float32
) throws {
  var mutableValue = value
  let size: UInt32 = UInt32(MemoryLayout<Float32>.size)
  try throwIfError(
    AudioObjectSetPropertyData(objectId, &address, 0, nil, size, &mutableValue),
    "AudioObjectSetPropertyData(Float32 selector \(address.mSelector))"
  )
}

func getAudioValueRangeProperty(
  objectId: AudioObjectID,
  address: inout AudioObjectPropertyAddress
) throws -> AudioValueRange {
  var range = AudioValueRange(mMinimum: 0, mMaximum: 0)
  var size: UInt32 = UInt32(MemoryLayout<AudioValueRange>.size)
  try throwIfError(
    AudioObjectGetPropertyData(objectId, &address, 0, nil, &size, &range),
    "AudioObjectGetPropertyData(AudioValueRange selector \(address.mSelector))"
  )
  return range
}

func convertScalarToDecibels(
  deviceId: AudioDeviceID,
  scalar: Float32
) throws -> Float32 {
  var address = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyVolumeScalarToDecibels,
    mScope: kAudioDevicePropertyScopeOutput,
    mElement: kAudioObjectPropertyElementMain
  )

  var inputScalar = scalar
  var outputDecibels: Float32 = 0
  var outputSize: UInt32 = UInt32(MemoryLayout<Float32>.size)

  try throwIfError(
    AudioObjectGetPropertyData(deviceId, &address, UInt32(MemoryLayout<Float32>.size), &inputScalar, &outputSize, &outputDecibels),
    "AudioObjectGetPropertyData(kAudioDevicePropertyVolumeScalarToDecibels)"
  )

  return outputDecibels
}

func convertDecibelsToScalar(
  deviceId: AudioDeviceID,
  decibels: Float32
) throws -> Float32 {
  var address = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyVolumeDecibelsToScalar,
    mScope: kAudioDevicePropertyScopeOutput,
    mElement: kAudioObjectPropertyElementMain
  )

  var inputDecibels = decibels
  var outputScalar: Float32 = 0
  var outputSize: UInt32 = UInt32(MemoryLayout<Float32>.size)

  try throwIfError(
    AudioObjectGetPropertyData(deviceId, &address, UInt32(MemoryLayout<Float32>.size), &inputDecibels, &outputSize, &outputScalar),
    "AudioObjectGetPropertyData(kAudioDevicePropertyVolumeDecibelsToScalar)"
  )

  return outputScalar
}

// MARK: - Main logic

func getTargetDeviceId(named targetName: String) throws -> AudioDeviceID {
  let deviceIds = try getAllDeviceIds()
  for deviceId in deviceIds {
    let name = try getDeviceName(deviceId: deviceId)
    if name == targetName {
      return deviceId
    }
  }
  throw CoreAudioError.deviceNotFound(targetName)
}

func runStepper() throws {
  let deviceId = try getTargetDeviceId(named: targetDeviceName)
  let actualName = try getDeviceName(deviceId: deviceId)

  let outputChannels = try getTotalOutputChannelCount(deviceId: deviceId)
  if outputChannels <= 0 {
    throw CoreAudioError.noOutputChannels(actualName)
  }

  var decibelsAddress = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyVolumeDecibels,
    mScope: kAudioDevicePropertyScopeOutput,
    mElement: kAudioObjectPropertyElementMain
  )

  var scalarAddress = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyVolumeScalar,
    mScope: kAudioDevicePropertyScopeOutput,
    mElement: kAudioObjectPropertyElementMain
  )

  let hasDecibels = audioObjectHasProperty(objectId: deviceId, address: &decibelsAddress)
  let hasScalar = audioObjectHasProperty(objectId: deviceId, address: &scalarAddress)

  if !hasDecibels && !hasScalar {
    throw CoreAudioError.volumeControlUnavailable(actualName)
  }

  var rangeAddress = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyVolumeRangeDecibels,
    mScope: kAudioDevicePropertyScopeOutput,
    mElement: kAudioObjectPropertyElementMain
  )

  let range: AudioValueRange
  if audioObjectHasProperty(objectId: deviceId, address: &rangeAddress) {
    range = try getAudioValueRangeProperty(objectId: deviceId, address: &rangeAddress)
  } else {
    range = AudioValueRange(mMinimum: -96, mMaximum: 0)
  }

  let minDecibels = Float32(range.mMinimum)
  let maxDecibels = Float32(range.mMaximum)

  func getCurrentDecibels() throws -> Float32 {
    if hasDecibels {
      return try getFloat32Property(objectId: deviceId, address: &decibelsAddress)
    }

    let currentScalar = try getFloat32Property(objectId: deviceId, address: &scalarAddress)
    return try convertScalarToDecibels(deviceId: deviceId, scalar: currentScalar)
  }

  func setTargetDecibels(_ targetDecibels: Float32) throws {
    let clamped = min(max(targetDecibels, minDecibels), maxDecibels)

    if hasDecibels {
      try setFloat32Property(objectId: deviceId, address: &decibelsAddress, value: clamped)
      return
    }

    let scalar = try convertDecibelsToScalar(deviceId: deviceId, decibels: clamped)
    try setFloat32Property(objectId: deviceId, address: &scalarAddress, value: scalar)
  }

  let dateFormatter = ISO8601DateFormatter()
  print("[\(dateFormatter.string(from: Date()))] Using device: \(actualName)")
  print("[\(dateFormatter.string(from: Date()))] Output range dB: \(minDecibels) to \(maxDecibels)")
  print("[\(dateFormatter.string(from: Date()))] Step: +\(stepDecibels) dB every \(Int(secondsToWaitBetweenSteps)) seconds")

  var stepCount = 0

  while true {
    if let maximumStepCount, stepCount >= maximumStepCount {
      print("[\(dateFormatter.string(from: Date()))] Reached maximumStepCount \(maximumStepCount), stopping")
      break
    }

    let currentDecibels = try getCurrentDecibels()
    let nextDecibels = min(currentDecibels + stepDecibels, maxDecibels)

    if nextDecibels == currentDecibels {
      print("[\(dateFormatter.string(from: Date()))] Already at max dB \(currentDecibels), stopping")
      break
    }

    try setTargetDecibels(nextDecibels)
    let confirmedDecibels = try getCurrentDecibels()

    stepCount += 1
    print("[\(dateFormatter.string(from: Date()))] Step \(stepCount): \(currentDecibels) dB -> \(confirmedDecibels) dB")

    Thread.sleep(forTimeInterval: secondsToWaitBetweenSteps)
  }
}

do {
  try runStepper()
} catch {
  fputs("Error: \(error)\n", stderr)

  do {
    let deviceIds = try getAllDeviceIds()
    let names = try deviceIds.map { try getDeviceName(deviceId: $0) }.sorted()
    fputs("Available audio devices:\n", stderr)
    for name in names {
      fputs("  - \(name)\n", stderr)
    }
  } catch {
    fputs("Also failed to list devices: \(error)\n", stderr)
  }

  exit(1)
}
