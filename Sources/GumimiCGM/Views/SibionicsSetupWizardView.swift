import SwiftUI
import UIKit
import ImageIO
import AVFoundation
import PhotosUI
import Vision
import SibionicsKit

struct SibionicsSetupWizardView: View {
    @EnvironmentObject var appState: AppStateViewModel
    @Environment(\.dismiss) private var dismiss

    private let replacingSensor: SensorRecord?

    @State private var selectedVariant: SibionicsVariant
    @State private var probeCodeInput: String = ""
    @State private var transmitterInput: String
    @State private var macInput: String
    @State private var selectedBleUUID: UUID?
    @State private var scannerTarget: ScanTarget?
    @State private var probePhotoItem: PhotosPickerItem?
    @State private var transmitterPhotoItem: PhotosPickerItem?
    @State private var statusMessage: String?
    @State private var didStartWizardScan: Bool = false
    @State private var didSaveNewSensor: Bool = false

    init(replacingSensor: SensorRecord? = nil) {
        self.replacingSensor = replacingSensor
        _selectedVariant = State(initialValue: replacingSensor?.variant ?? .sibionics2)
        _transmitterInput = State(initialValue: replacingSensor?.bleName ?? "")
        _macInput = State(initialValue: replacingSensor?.macAddress ?? "")
        _selectedBleUUID = State(initialValue: replacingSensor.flatMap { UUID(uuidString: $0.blePeripheralUUID) })
    }

    enum ScanTarget: Identifiable {
        case probe, transmitter
        var id: Int { self == .probe ? 1 : 2 }
    }

    private var previewIdentity: SibionicsQrDecoder.DecodedSetupIdentity {
        SibionicsQrDecoder.buildIdentity(
            probeQrOrCode: probeCodeInput,
            transmitterQrOrBleName: transmitterInput,
            variant: selectedVariant
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                if let prev = replacingSensor {
                    Section("Замена иглы на трансмиттере \(prev.displayName)") {
                        Text("1. Отсоедините трансмиттер \(prev.displayName) от старой иглы и закрепите его на новой игле.\n2. Отсканируйте QR / DataMatrix с коробки новой иглы (敷贴器组件包) ниже.\n3. Трансмиттер и MAC уже подставлены. Вся история старой иглы полностью сохранится.")
                            .font(.caption)
                            .foregroundColor(GumimiTheme.inRange)
                    }
                }

                Section("1. Модель датчика") {
                    Picker("Тип датчика", selection: $selectedVariant) {
                        ForEach(SibionicsVariant.allCases) { v in
                            Text(v.displayNameRu).tag(v)
                        }
                    }
                    if selectedVariant == .sibionics2 {
                        Text("Для китайской модели 硅基轻享 нужно отсканировать маленькую коробку с сенсором (敷贴器组件包) для точной калибровки и выбрать трансмиттер (发射器).")
                            .font(.caption)
                            .foregroundColor(GumimiTheme.textSecondary)
                    }
                }

                Section("2. Сенсор / Коробка с иглой (敷贴器组件包)") {
                    TextField("QR-код или код сенсора", text: $probeCodeInput)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)

                    Button {
                        scannerTarget = .probe
                    } label: {
                        Label("Сканировать камерой (QR / DataMatrix)", systemImage: "qrcode.viewfinder")
                    }

                    PhotosPicker(selection: $probePhotoItem, matching: .images) {
                        Label("Выбрать код из Фото (медиатеки)", systemImage: "photo.on.rectangle")
                    }
                    .onChange(of: probePhotoItem) { item in
                        decodeFromPhoto(item, target: .probe)
                    }

                    if !probeCodeInput.isEmpty {
                        Text(previewIdentity.sensitivitySourceRu)
                            .font(.caption.bold())
                            .foregroundColor(GumimiTheme.inRange)
                    } else if replacingSensor != nil && selectedVariant == .sibionics2 {
                        Text("Отсканируйте код с новой коробки иглы — без него будет использована стандартная чувствительность 1.27.")
                            .font(.caption)
                            .foregroundColor(GumimiTheme.high)
                    }
                }

                Section("3. Трансмиттер (发射器) и Bluetooth") {
                    TextField("Имя / Серийник трансмиттера (напр. P225...)", text: $transmitterInput)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)

                    Button {
                        scannerTarget = .transmitter
                    } label: {
                        Label("Сканировать коробку трансмиттера", systemImage: "barcode.viewfinder")
                    }

                    PhotosPicker(selection: $transmitterPhotoItem, matching: .images) {
                        Label("Выбрать код трансмиттера из Фото", systemImage: "photo.on.rectangle")
                    }
                    .onChange(of: transmitterPhotoItem) { item in
                        decodeFromPhoto(item, target: .transmitter)
                    }

                    Button {
                        didStartWizardScan = true
                        appState.bleManager.startScanForWizard()
                    } label: {
                        HStack {
                            Label("Найти трансмиттер рядом по Bluetooth", systemImage: "dot.radiowaves.left.and.right")
                            Spacer()
                            if case .scanning = appState.bleManager.connectionState {
                                ProgressView()
                            }
                        }
                    }

                    ForEach(appState.bleManager.discoveredDevices) { dev in
                        Button {
                            selectedBleUUID = dev.id
                            transmitterInput = dev.name
                            if let mac = dev.candidateMac, macInput.isEmpty {
                                macInput = mac
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(dev.name).foregroundColor(.white).bold()
                                    if let m = dev.candidateMac {
                                        Text("MAC: \(m)").font(.caption2).foregroundColor(GumimiTheme.forecast)
                                    }
                                }
                                Spacer()
                                Text("\(dev.rssi) dBm").font(.caption2).foregroundColor(.gray)
                                if selectedBleUUID == dev.id {
                                    Image(systemName: "checkmark.circle.fill").foregroundColor(GumimiTheme.inRange)
                                }
                            }
                        }
                    }
                }

                Section("4. Bluetooth MAC-адрес (если просит авторизацию)") {
                    TextField("XX:XX:XX:XX:XX:XX (необязательно для скана)", text: $macInput)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                    Text("iPhone скрывает MAC-адреса по правилам Apple. У многоразового трансмиттера 发射器 MAC-адрес всегда один и тот же — его можно 1 раз посмотреть в JugglucoNG на Android (карточка датчика) и вписать сюда.")
                        .font(.caption)
                        .foregroundColor(GumimiTheme.textSecondary)
                }

                if let msg = statusMessage {
                    Section {
                        Text(msg).font(.caption).foregroundColor(GumimiTheme.high)
                    }
                }

                Section {
                    Button {
                        if didStartWizardScan {
                            appState.bleManager.stopScan()
                            didStartWizardScan = false
                        }
                        didSaveNewSensor = true
                        appState.pairNewSensor(
                            variant: selectedVariant,
                            probeQrOrCode: probeCodeInput,
                            transmitterQrOrBleName: transmitterInput,
                            macAddress: macInput,
                            blePeripheralUUID: selectedBleUUID
                        )
                        dismiss()
                    } label: {
                        Text(replacingSensor != nil ? "Запустить новую иглу" : "Сохранить и подключить датчик")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .foregroundColor(.black)
                    }
                    .listRowBackground(GumimiTheme.inRange)
                    .disabled(probeCodeInput.trimmingCharacters(in: .whitespaces).isEmpty && transmitterInput.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle(replacingSensor != nil ? "Замена иглы" : "Подключение Sibionics")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") {
                        appState.bleManager.stopScan()
                        dismiss()
                    }
                }
            }
            .sheet(item: $scannerTarget) { target in
                BarcodeCameraScannerSheet { code in
                    if target == .probe {
                        probeCodeInput = code
                    } else {
                        transmitterInput = code
                    }
                    scannerTarget = nil
                }
            }
            .onDisappear {
                // Only cancel wizard scan if user dismissed without saving; never stop
                // a freshly started connection scan kicked off by pairNewSensor().
                if didStartWizardScan && !didSaveNewSensor {
                    appState.bleManager.stopScan()
                }
            }
        }
    }

    private func decodeFromPhoto(_ item: PhotosPickerItem?, target: ScanTarget) {
        guard let item else { return }
        if target == .probe {
            probePhotoItem = nil
        } else {
            transmitterPhotoItem = nil
        }
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let uiImg = UIImage(data: data),
                  let cgImg = uiImg.cgImage else {
                await MainActor.run {
                    statusMessage = "Не удалось прочитать изображение."
                }
                return
            }
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.dataMatrix, .qr, .aztec, .code128]
            let orient = CGImagePropertyOrientation(gumimiUiOrientation: uiImg.imageOrientation)
            let handler = VNImageRequestHandler(cgImage: cgImg, orientation: orient, options: [:])
            try? handler.perform([request])
            let observations: [VNObservation] = request.results ?? []
            if let barcode = observations.first(where: { $0 is VNBarcodeObservation }) as? VNBarcodeObservation,
               let payload = barcode.payloadStringValue,
               !payload.isEmpty {
                await MainActor.run {
                    if target == .probe { probeCodeInput = payload } else { transmitterInput = payload }
                    statusMessage = "Штрихкод распознан с фото!"
                }
            } else {
                await MainActor.run {
                    statusMessage = "На фото не найден DataMatrix или QR-код Sibionics."
                }
            }
        }
    }
}

private extension CGImagePropertyOrientation {
    init(gumimiUiOrientation: UIImage.Orientation) {
        switch gumimiUiOrientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}

struct BarcodeCameraScannerSheet: View {
    @Environment(\.dismiss) private var dismiss
    var onScanned: (String) -> Void

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                CameraBarcodeRepresentable { code in
                    onScanned(code)
                }
                .ignoresSafeArea()

                Text("Наведите камеру на квадратный DataMatrix / QR-код на коробке Sibionics")
                    .font(.caption.bold())
                    .foregroundColor(.white)
                    .padding(12)
                    .background(Capsule().fill(Color.black.opacity(0.7)))
                    .padding(.bottom, 28)
            }
            .navigationTitle("Сканер кода")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
        }
    }
}

final class BarcodeScannerViewController: UIViewController {
    var session: AVCaptureSession?
    var previewLayer: AVCaptureVideoPreviewLayer?

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let activeSession = session
        DispatchQueue.global(qos: .userInitiated).async {
            if activeSession?.isRunning == true {
                activeSession?.stopRunning()
            }
        }
    }
}

struct CameraBarcodeRepresentable: UIViewControllerRepresentable {
    var onFound: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFound: onFound) }

    func makeUIViewController(context: Context) -> UIViewController {
        let vc = BarcodeScannerViewController()
        let session = AVCaptureSession()
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            return vc
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        if session.canAddOutput(output) {
            session.addOutput(output)
            output.setMetadataObjectsDelegate(context.coordinator, queue: DispatchQueue.main)
            let wanted: [AVMetadataObject.ObjectType] = [.dataMatrix, .qr, .aztec, .code128]
            output.metadataObjectTypes = wanted.filter { output.availableMetadataObjectTypes.contains($0) }
        }
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = vc.view.bounds
        vc.view.layer.addSublayer(preview)
        vc.session = session
        vc.previewLayer = preview
        context.coordinator.session = session
        DispatchQueue.global(qos: .userInitiated).async {
            session.startRunning()
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        if let scannerVC = uiViewController as? BarcodeScannerViewController {
            scannerVC.previewLayer?.frame = scannerVC.view.bounds
        }
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let onFound: (String) -> Void
        var session: AVCaptureSession?
        private var didEmit = false

        init(onFound: @escaping (String) -> Void) {
            self.onFound = onFound
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !didEmit,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let str = obj.stringValue, !str.isEmpty else { return }
            didEmit = true
            let activeSession = session
            DispatchQueue.global(qos: .userInitiated).async {
                activeSession?.stopRunning()
            }
            onFound(str)
        }
    }
}
