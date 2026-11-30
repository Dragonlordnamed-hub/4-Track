import AVFoundation

/// A second way to hear the mic: AVCaptureSession, the route camera apps use. It doesn't share the audio
/// engine's own mic input, which iOS leaves silent when the iPhone mic records while AirPods play.
final class CaptureMic: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "capture-mic")
    /// Called on a background queue with mono samples, their sample rate and the host time of the first one.
    var onAudio: ((UnsafePointer<Float>, Int, Double, UInt64) -> Void)?
    private var scratch: [Float] = []

    func start() -> Bool {
        // Keep the app's own audio settings (iPhone mic, AirPods on full quality); don't let capture change them.
        session.automaticallyConfiguresApplicationAudioSession = false
        session.usesApplicationAudioSession = true
        guard let mic = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: mic) else { return false }
        let output = AVCaptureAudioDataOutput()
        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else { session.commitConfiguration(); return false }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
        session.commitConfiguration()
        queue.async { self.session.startRunning() }
        return true
    }

    func stop() {
        onAudio = nil
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let desc = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else { return }
        let frames = CMSampleBufferGetNumSamples(sb)
        guard frames > 0 else { return }
        let list = AudioBufferList.allocate(maximumBuffers: 8)
        defer { free(list.unsafeMutablePointer) }
        var block: CMBlockBuffer?
        let err = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sb, bufferListSizeNeededOut: nil, bufferListOut: list.unsafeMutablePointer,
            bufferListSize: AudioBufferList.sizeInBytes(maximumBuffers: 8),
            blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &block)
        guard err == noErr, let first = list.first, let raw = first.mData else { return }
        // First channel only, as 32-bit float (capture usually hands over 16-bit whole numbers).
        let interleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        let stride = interleaved ? Int(max(1, asbd.mChannelsPerFrame)) : 1
        if scratch.count < frames { scratch = [Float](repeating: 0, count: frames) }
        if asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0 {
            let p = raw.assumingMemoryBound(to: Float.self)
            for i in 0..<frames { scratch[i] = p[i * stride] }
        } else if asbd.mBitsPerChannel == 32 {
            let p = raw.assumingMemoryBound(to: Int32.self)
            for i in 0..<frames { scratch[i] = Float(p[i * stride]) / 2147483648 }
        } else {
            let p = raw.assumingMemoryBound(to: Int16.self)
            for i in 0..<frames { scratch[i] = Float(p[i * stride]) / 32768 }
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        let host = pts.isValid ? CMClockConvertHostTimeToSystemUnits(pts) : mach_absolute_time()
        scratch.withUnsafeBufferPointer { onAudio?($0.baseAddress!, frames, asbd.mSampleRate, host) }
    }
}
