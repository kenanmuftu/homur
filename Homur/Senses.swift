import ARKit
import CoreImage
import ImageIO
import simd

/// Sayfaya saniyede ~15 kez giden rapor. Uzaklıklar metre.
struct SenseReport: Encodable {
    struct Face: Encodable {
        var x: Double   // -1 sol, +1 sağ (ekrana bakan kişiye göre)
        var y: Double   // -1 yukarı, +1 aşağı
        var d: Double
    }
    var face: Face?
    var ahead: Double?      // arka kameranın tam ortası
    var near: Double?       // orta bölgedeki en yakın şey
    var mesh = 0            // LiDAR haritasındaki parça sayısı
    var tracking = "yok"
    var faceSupported = false
    var lidarSupported = false
    var note: String?
}

/// Homur'un gözü: arka kamera + LiDAR ile odayı, aynı anda ön kamera ile yüzü izler.
final class Senses: NSObject, ARSessionDelegate {
    var onReport: ((SenseReport) -> Void)?

    private let session = ARSession()
    private var lastSent: TimeInterval = 0
    private var note: String?
    private var triedWithoutMesh = false

    private let faceSupported = ARWorldTrackingConfiguration.supportsUserFaceTracking
    private let lidarSupported = ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)

    override init() {
        super.init()
        session.delegate = self     // delegateQueue boş: çağrılar ana iş parçacığında gelir
    }

    func start(mesh: Bool = true) {
        guard ARWorldTrackingConfiguration.isSupported else {
            note = "Bu cihazda ARKit yok (simülatörde sensörler çalışmaz)."
            reportNoteOnly()
            return
        }
        let config = ARWorldTrackingConfiguration()
        config.userFaceTrackingEnabled = faceSupported
        if lidarSupported { config.frameSemantics.insert(.sceneDepth) }
        if mesh && ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            config.sceneReconstruction = .mesh
        }
        session.run(config, options: [.resetTracking, .removeExistingAnchors])
    }

    /// Arka kameranın o anki tek karesi, küçültülmüş JPEG.
    func photo() -> Data? {
        guard let buffer = session.currentFrame?.capturedImage,
              let color = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let upright = CIImage(cvPixelBuffer: buffer).oriented(.right)
        let scale = min(1, 1024 / max(upright.extent.width, upright.extent.height))
        let small = upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        return CIContext().jpegRepresentation(of: small, colorSpace: color, options: [quality: 0.7])
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard frame.timestamp - lastSent > 1.0 / 15.0 else { return }
        lastSent = frame.timestamp

        var report = emptyReport()
        report.tracking = Self.describe(frame.camera.trackingState)
        report.mesh = frame.anchors.reduce(0) { $0 + ($1 is ARMeshAnchor ? 1 : 0) }

        if let face = frame.anchors.compactMap({ $0 as? ARFaceAnchor }).first(where: { $0.isTracked }) {
            report.face = Self.locate(face, from: frame.camera)
        }
        if let depth = frame.sceneDepth?.depthMap {
            let reading = Self.read(depth)
            report.ahead = reading.ahead
            report.near = reading.near
        }
        onReport?(report)
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        if (error as? ARError)?.code == .cameraUnauthorized {
            note = "Kamera izni yok. Ayarlar'da Homur'a kamera izni ver."
        } else if !triedWithoutMesh {
            // Asıl merak ettiğimiz soru: yüz takibi ile LiDAR haritası birlikte olmuyorsa burada görürüz.
            triedWithoutMesh = true
            note = "Haritasız devam ediyorum: \(error.localizedDescription)"
            start(mesh: false)
        } else {
            note = "Kamera durdu: \(error.localizedDescription)"
        }
        reportNoteOnly()
    }

    func sessionWasInterrupted(_ session: ARSession) {
        lastSent = 0
    }

    // MARK: Hesaplar

    private func emptyReport() -> SenseReport {
        var report = SenseReport()
        report.faceSupported = faceSupported
        report.lidarSupported = lidarSupported
        report.note = note
        return report
    }

    private func reportNoteOnly() { onReport?(emptyReport()) }

    /// ARKit kamera ekseni: x telefonun uzun kenarı boyunca aşağı, z ekrandan sana doğru.
    /// Telefon dik dururken bu yüzden sağ = +y, aşağı = +x olur.
    private static func locate(_ face: ARFaceAnchor, from camera: ARCamera) -> SenseReport.Face {
        let p = simd_mul(camera.transform.inverse, face.transform).columns.3
        let z = max(p.z, 0.05)
        let right = atan2(p.y, z) / (35 * .pi / 180)
        let down = atan2(p.x, z) / (30 * .pi / 180)
        return .init(x: Double(min(1, max(-1, right))),
                     y: Double(min(1, max(-1, down))),
                     d: Double(simd_length(simd_float3(p.x, p.y, p.z))))
    }

    private static func read(_ map: CVPixelBuffer) -> (ahead: Double?, near: Double?) {
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return (nil, nil) }
        let width = CVPixelBufferGetWidth(map)
        let height = CVPixelBufferGetHeight(map)
        let stride = CVPixelBufferGetBytesPerRow(map)

        func values(halfWidth: Int, halfHeight: Int, step: Int) -> [Float32] {
            var found: [Float32] = []
            for y in Swift.stride(from: height / 2 - halfHeight, through: height / 2 + halfHeight, by: step) {
                let row = (base + y * stride).assumingMemoryBound(to: Float32.self)
                for x in Swift.stride(from: width / 2 - halfWidth, through: width / 2 + halfWidth, by: step) {
                    let value = row[x]
                    if value.isFinite && value > 0 { found.append(value) }
                }
            }
            return found.sorted()
        }

        let center = values(halfWidth: 4, halfHeight: 4, step: 1)
        let wide = values(halfWidth: width / 5, halfHeight: height / 5, step: 3)
        let ahead = center.isEmpty ? nil : Double(center[center.count / 2])
        let near = wide.isEmpty ? nil : Double(wide[wide.count / 20])   // tek tük gürültüyü atla
        return (ahead, near)
    }

    private static func describe(_ state: ARCamera.TrackingState) -> String {
        switch state {
        case .normal: return "iyi"
        case .notAvailable: return "yok"
        case .limited(.initializing): return "ısınıyor"
        case .limited(.excessiveMotion): return "çok hızlı hareket"
        case .limited(.insufficientFeatures): return "ortam karanlık ya da düz"
        case .limited(.relocalizing): return "yerini arıyor"
        case .limited: return "sınırlı"
        }
    }
}
