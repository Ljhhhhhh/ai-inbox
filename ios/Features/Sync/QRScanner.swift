import AVFoundation
import SwiftUI
import UIKit

/// 相机只用来认二维码：不拍照、不录像、不保存画面。
struct QRScanner: UIViewRepresentable {
    let found: (String) -> Void
    let failed: () -> Void

    /// 安装包没写相机用途说明时请求权限会直接崩溃，先查一下。
    static var packaged: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.preview.videoGravity = .resizeAspectFill
        context.coordinator.found = found
        context.coordinator.start(in: view, failed: failed)
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        context.coordinator.found = found
    }

    static func dismantleUIView(_ view: PreviewView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
        var found: ((String) -> Void)?
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "fubiao.qr")
        private var last = ""

        func start(in view: PreviewView, failed: @escaping () -> Void) {
            guard let camera = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: camera) else {
                DispatchQueue.main.async(execute: failed)
                return
            }
            let output = AVCaptureMetadataOutput()
            guard session.canAddInput(input), session.canAddOutput(output) else {
                DispatchQueue.main.async(execute: failed)
                return
            }
            session.addInput(input)
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = output.availableMetadataObjectTypes.contains(.qr) ? [.qr] : []
            view.preview.session = session
            queue.async { [session] in session.startRunning() }
        }

        func stop() {
            found = nil
            queue.async { [session] in session.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, text != last else { return }
            // 同一个码停在画面里只报一次。
            last = text
            found?(text)
        }
    }
}
