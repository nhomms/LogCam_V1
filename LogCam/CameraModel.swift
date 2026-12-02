import AVFoundation
import Photos
import SwiftUI

enum LogProfile: Int, CaseIterable, Identifiable {
    case slog3, vlog, applelog, hlg
    var id: Int { rawValue }
    var name: String { ["S-Log3", "V-Log", "Apple Log", "HLG"][rawValue] }
}

final class CameraModel: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let q = DispatchQueue(label: "logcam.capture")
    private let videoOut = AVCaptureVideoDataOutput()
    private let audioOut = AVCaptureAudioDataOutput()
    private var device: AVCaptureDevice?
    private var recorder: LogRecorder?
    private var recording = false
    private var liveProfile: Int32 = 0
    private var liveGain: Float = 1

    @Published var isRecording = false
    @Published var status = ""
    @Published var profile: LogProfile = .slog3 { didSet { liveProfile = Int32(profile.rawValue) } }
    @Published var evOffset: Float = 0 { didSet { liveGain = pow(2, evOffset) } }
    @Published var width = 3840 { didSet { applyFormat() } }
    @Published var fps = 30 { didSet { applyFormat() } }
    @Published var manualExposure = false { didSet { applyExposure() } }
    @Published var iso: Float = 100 { didSet { applyExposure() } }
    @Published var shutter: Double = 60 { didSet { applyExposure() } }
    @Published var manualFocus = false { didSet { applyFocus() } }
    @Published var lens: Float = 0.5 { didSet { applyFocus() } }

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else { return }
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                self.q.async { self.configure() }
            }
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in }
    }

    private func configure() {
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let vin = try? AVCaptureDeviceInput(device: dev) else { return }
        device = dev
        session.beginConfiguration()
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        session.sessionPreset = .inputPriority
        if session.canAddInput(vin) { session.addInput(vin) }
        if let mic = AVCaptureDevice.default(for: .audio),
           let ain = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(ain) { session.addInput(ain) }
        videoOut.alwaysDiscardsLateVideoFrames = true
        videoOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange]
        videoOut.setSampleBufferDelegate(self, queue: q)
        audioOut.setSampleBufferDelegate(self, queue: q)
        if session.canAddOutput(videoOut) { session.addOutput(videoOut) }
        if session.canAddOutput(audioOut) { session.addOutput(audioOut) }
        session.commitConfiguration()
        applyFormatNow()
        session.startRunning()
    }

    private func applyFormat() {
        q.async { self.applyFormatNow() }
    }

    private func applyFormatNow() {
        guard let dev = device, !recording else { return }
        let w = Int32(width)
        let rate = Double(fps)
        let matches = dev.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width == w
                && CMFormatDescriptionGetMediaSubType(f.formatDescription) == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                && f.supportedColorSpaces.contains(.HLG_BT2020)
                && f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= rate && $0.maxFrameRate >= rate }
        }
        guard let fmt = matches.first(where: { !$0.isVideoBinned }) ?? matches.first else {
            DispatchQueue.main.async { self.status = "No 10-bit HLG format for this setting" }
            return
        }
        do {
            try dev.lockForConfiguration()
            dev.activeFormat = fmt
            dev.activeColorSpace = .HLG_BT2020
            let d = CMTime(value: 1, timescale: CMTimeScale(fps))
            dev.activeVideoMinFrameDuration = d
            dev.activeVideoMaxFrameDuration = d
            dev.unlockForConfiguration()
            DispatchQueue.main.async { self.status = "" }
        } catch {
            DispatchQueue.main.async { self.status = "Format error" }
        }
        applyExposureNow()
        applyFocusNow()
    }

    private func applyExposure() {
        q.async { self.applyExposureNow() }
    }

    private func applyExposureNow() {
        guard let dev = device else { return }
        let manual = manualExposure
        let isoValue = min(max(iso, dev.activeFormat.minISO), dev.activeFormat.maxISO)
        var dur = CMTime(value: 1, timescale: CMTimeScale(max(shutter, 1)))
        dur = CMTimeMaximum(dur, dev.activeFormat.minExposureDuration)
        dur = CMTimeMinimum(dur, dev.activeMaxExposureDuration)
        do {
            try dev.lockForConfiguration()
            if manual {
                dev.setExposureModeCustom(duration: dur, iso: isoValue, completionHandler: nil)
            } else {
                dev.exposureMode = .continuousAutoExposure
            }
            dev.unlockForConfiguration()
        } catch {}
    }

    private func applyFocus() {
        q.async { self.applyFocusNow() }
    }

    private func applyFocusNow() {
        guard let dev = device else { return }
        let manual = manualFocus
        let pos = lens
        do {
            try dev.lockForConfiguration()
            if manual {
                dev.setFocusModeLocked(lensPosition: pos, completionHandler: nil)
            } else if dev.isFocusModeSupported(.continuousAutoFocus) {
                dev.focusMode = .continuousAutoFocus
            }
            dev.unlockForConfiguration()
        } catch {}
    }

    func focus(at point: CGPoint) {
        q.async {
            guard let dev = self.device, dev.isFocusPointOfInterestSupported else { return }
            do {
                try dev.lockForConfiguration()
                dev.focusPointOfInterest = point
                dev.focusMode = .autoFocus
                dev.unlockForConfiguration()
                DispatchQueue.main.async { self.manualFocus = false }
            } catch {}
        }
    }

    func toggleRecord() {
        q.async {
            if self.recording { self.stopRecording() } else { self.startRecording() }
        }
    }

    private func startRecording() {
        guard let dev = device else { return }
        let dims = CMVideoFormatDescriptionGetDimensions(dev.activeFormat.formatDescription)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let stamp = Int(Date().timeIntervalSince1970)
        let url = docs.appendingPathComponent("LogCam_\(stamp)_\(profile.name).mov")
        let audio = audioOut.recommendedAudioSettingsForAssetWriter(writingTo: .mov) as? [String: Any]
        guard let r = LogRecorder(url: url, width: Int(dims.width), height: Int(dims.height), audioSettings: audio) else {
            DispatchQueue.main.async { self.status = "Recorder failed to start" }
            return
        }
        recorder = r
        recording = true
        DispatchQueue.main.async { self.isRecording = true; self.status = "" }
    }

    private func stopRecording() {
        guard let r = recorder else { return }
        recorder = nil
        recording = false
        DispatchQueue.main.async { self.isRecording = false }
        r.finish { url in
            guard let url else {
                DispatchQueue.main.async { self.status = "Save failed" }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { ok, _ in
                DispatchQueue.main.async { self.status = ok ? "Saved to Photos and Files" : "Saved to Files only" }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let r = recorder else { return }
        if output === videoOut {
            r.appendVideo(sampleBuffer, profile: liveProfile, gain: liveGain)
        } else {
            r.appendAudio(sampleBuffer)
        }
    }
}
