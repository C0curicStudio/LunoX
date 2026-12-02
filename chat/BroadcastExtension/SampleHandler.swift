import ReplayKit
import CoreImage
import UIKit

/// 屏幕共享（系统广播）：每秒取一帧，缩小成 JPEG 放进 App Group 给 LunoX 读取。
final class SampleHandler: RPBroadcastSampleHandler {
    private let ci = CIContext()
    private var last = Date.distantPast

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) { ScreenFrame.clear() }

    override func broadcastFinished() { ScreenFrame.clear() }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, Date().timeIntervalSince(last) >= 1.0,
              let px = CMSampleBufferGetImageBuffer(sampleBuffer), let url = ScreenFrame.url else { return }
        last = Date()
        var img = CIImage(cvPixelBuffer: px)
        let scale = min(1, 720 / img.extent.width)
        img = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let opts: [CIImageRepresentationOption: Any] = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.5]
        if let data = ci.jpegRepresentation(of: img, colorSpace: CGColorSpaceCreateDeviceRGB(), options: opts) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
