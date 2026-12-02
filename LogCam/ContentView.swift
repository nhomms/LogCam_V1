import SwiftUI
import AVFoundation

final class PreviewUIView: UIView {
    var onTap: ((CGPoint) -> Void)?

    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = previewLayer.captureDevicePointConverted(fromLayerPoint: g.location(in: self))
        onTap?(p)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let c = previewLayer.connection, c.isVideoRotationAngleSupported(0) {
            c.videoRotationAngle = 0
        }
    }
}

struct PreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    let onTap: (CGPoint) -> Void

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspect
        v.onTap = onTap
        return v
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
}

struct ContentView: View {
    @StateObject private var cam = CameraModel()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PreviewView(session: cam.session, onTap: cam.focus(at:)).ignoresSafeArea()
            HStack(alignment: .bottom) {
                controls
                Spacer()
                VStack {
                    Spacer()
                    Button(action: cam.toggleRecord) {
                        ZStack {
                            Circle().stroke(.white, lineWidth: 4).frame(width: 72, height: 72)
                            RoundedRectangle(cornerRadius: cam.isRecording ? 6 : 30)
                                .fill(.red)
                                .frame(width: cam.isRecording ? 30 : 58, height: cam.isRecording ? 30 : 58)
                        }
                    }
                }
            }
            .padding()
            VStack {
                if !cam.status.isEmpty {
                    Text(cam.status)
                        .font(.footnote)
                        .padding(6)
                        .background(.black.opacity(0.6))
                        .cornerRadius(6)
                }
                Spacer()
            }
        }
        .onAppear { cam.start() }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Profile", selection: $cam.profile) {
                ForEach(LogProfile.allCases) { Text($0.name).tag($0) }
            }.pickerStyle(.segmented)
            HStack {
                Picker("Res", selection: $cam.width) {
                    Text("4K").tag(3840)
                    Text("1080p").tag(1920)
                }.pickerStyle(.segmented)
                Picker("FPS", selection: $cam.fps) {
                    Text("24").tag(24)
                    Text("30").tag(30)
                    Text("60").tag(60)
                }.pickerStyle(.segmented)
            }
            Toggle("Manual exposure", isOn: $cam.manualExposure)
            if cam.manualExposure {
                HStack {
                    Text("ISO \(Int(cam.iso))").frame(width: 70, alignment: .leading)
                    Slider(value: $cam.iso, in: 32...1600)
                }
                HStack {
                    Text("1/\(Int(cam.shutter))").frame(width: 70, alignment: .leading)
                    Slider(value: $cam.shutter, in: 24...2000)
                }
            }
            HStack {
                Text(String(format: "EI %+.1f", cam.evOffset)).frame(width: 70, alignment: .leading)
                Slider(value: $cam.evOffset, in: -3...3, step: 0.1)
            }
            Toggle("Manual focus", isOn: $cam.manualFocus)
            if cam.manualFocus {
                Slider(value: $cam.lens, in: 0...1)
            }
        }
        .font(.footnote)
        .padding(10)
        .frame(width: 330)
        .background(.black.opacity(0.55))
        .cornerRadius(10)
    }
}
