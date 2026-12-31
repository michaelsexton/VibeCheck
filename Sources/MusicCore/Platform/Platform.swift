// Who provides each of the interfaces in `Interfaces.swift`. Another system needs its own list here.
// `ArtColors` also has an Apple-only way in, from a `CGImage`.

#if canImport(Darwin)
typealias Math = AppleMath
typealias RealFFT = AppleFFT
typealias AudioDecoder = AppleAudioDecoder
public typealias TransitionMixer = AppleTransitionMixer
typealias FileTags = AppleTags
typealias Model = CoreMLModel
typealias InstrumentClassifier = AppleInstrumentClassifier
typealias SecretStore = AppleKeychain
typealias LoopbackListener = AppleLoopbackListener
typealias Hash = AppleHash
typealias Lock = AppleLock
typealias Drives = AppleDrives
typealias Zip = AppleZip

#else
#error("MusicCore has no providers for this system yet")
#endif
