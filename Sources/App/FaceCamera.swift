// FaceCamera.swift  (PhotoLab P22, PLAN.md section 8)
// Faces > Identify from Camera: the face tool's Webcam button - one picture from the Mac's camera
// (a print or a newspaper held up to it), named in the Faces window like a screen grab. The first
// frames are skipped (the camera is still finding its exposure; the face tool skipped black frames).

import AppKit
import AVFoundation
import CoreImage

final class FaceCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static let shared = FaceCamera()
    private let queue = DispatchQueue(label: "photolab.faces.camera")
    private var session: AVCaptureSession?
    private var frames = 0
    private var busy = false

    func capture() {
        guard !busy else { return }
        if #available(macOS 10.14, *) {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized: break
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { ok in DispatchQueue.main.async { if ok { self.capture() } } }
                return
            default:
                FaceWindow.alert("PhotoLab may not use the camera", "System Preferences > Security & Privacy > Privacy > Camera: tick PhotoLab.")
                return
            }
        }
        guard let dev = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: dev) else {
            FaceWindow.alert("No Webcam?", "Cannot capture image. You don't seem to have a web camera.")
            return
        }
        busy = true
        frames = 0
        let s = AVCaptureSession()
        s.sessionPreset = .high
        let out = AVCaptureVideoDataOutput()
        out.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        out.setSampleBufferDelegate(self, queue: queue)
        guard s.canAddInput(input), s.canAddOutput(out) else {
            busy = false
            FaceWindow.alert("No Webcam?", "The camera could not be used (another app may have it).")
            return
        }
        s.addInput(input)
        s.addOutput(out)
        session = s
        queue.async { s.startRunning() }
        // Never more than 10 seconds.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { if self.busy { self.finish(nil) } }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        frames += 1
        guard frames >= 15, let px = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ci = CIImage(cvPixelBuffer: px)
        guard let cg = CIContext().createCGImage(ci, from: ci.extent), !FaceCamera.isBlack(cg) || frames > 120 else { return }
        session?.stopRunning()
        DispatchQueue.main.async { self.finish(cg) }
    }

    private func finish(_ cg: CGImage?) {
        guard busy else { return }
        busy = false
        let s = session
        session = nil
        queue.async { s?.stopRunning() }
        guard let im = cg, let png = FaceWindow.png(im) else {
            FaceWindow.alert("No Webcam?", "Cannot capture image. You don't seem to have a web camera.")
            return
        }
        _ = App.files.makeDir(App.files.tempDir)
        let path = Paths.join(App.files.tempDir, "camera-\(UUID().uuidString).png")
        guard App.files.writeData(png, to: path) else { return }
        App.log.info("FACES camera: one picture taken")
        FaceWindow.shared.analyzeScreen(path, title: "Camera")
    }

    /// A frame with nothing in it yet (the camera starting).
    static func isBlack(_ im: CGImage) -> Bool {
        let w = 16, h = 16
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(im, in: CGRect(x: 0, y: 0, width: w, height: h))
        return !stride(from: 0, to: px.count, by: 4).contains { px[$0] > 8 || px[$0 + 1] > 8 || px[$0 + 2] > 8 }
    }
}
