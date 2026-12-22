// Decode a single MP4 with Apple's reader. Write interleaved stereo float PCM to stdout.
import AVFoundation

let asset = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments[1]))
let track = asset.tracks(withMediaType: .audio)[0]
let reader = try AVAssetReader(asset: asset)
let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
    AVFormatIDKey: kAudioFormatLinearPCM,
    AVLinearPCMBitDepthKey: 32,
    AVLinearPCMIsFloatKey: true,
    AVLinearPCMIsNonInterleaved: false
])
reader.add(output)
precondition(reader.startReading())
while let sample = output.copyNextSampleBuffer(), let buffer = CMSampleBufferGetDataBuffer(sample) {
    let length = CMBlockBufferGetDataLength(buffer)
    var data = Data(count: length)
    let status = data.withUnsafeMutableBytes { bytes in
        CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
    }
    precondition(status == kCMBlockBufferNoErr)
    FileHandle.standardOutput.write(data)
}
precondition(reader.status == .completed)
