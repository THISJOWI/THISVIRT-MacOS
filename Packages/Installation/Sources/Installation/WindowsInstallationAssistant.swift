import Foundation
import Domain

/// Information that might be reported from inside the Windows guest.
/// No guest communication channel is configured in this build (plan §6.C,
/// §10 Fase 5), so `nil` is the normal observed value.
public struct GuestDriverReport: Equatable, Sendable {
    public var guestToolsVersion: String?
    public var installedDriverFamilies: [DriverFamily]
    public var unknownDeviceIDs: [String]

    public init(
        guestToolsVersion: String? = nil,
        installedDriverFamilies: [DriverFamily] = [],
        unknownDeviceIDs: [String] = []
    ) {
        self.guestToolsVersion = guestToolsVersion
        self.installedDriverFamilies = installedDriverFamilies
        self.unknownDeviceIDs = unknownDeviceIDs
    }
}

/// Honest guest-side state (plan §6.C, §9 "Estado pendiente de comprobar").
public enum GuestToolsStatus: Equatable, Sendable {
    /// Valid information was received from Windows or explicitly confirmed.
    case observed(version: String?)
    /// No verified guest information is available yet.
    case pendingVerification
    /// An older report is no longer current (e.g. hardware changed).
    case unknown

    public var displayText: String {
        switch self {
        case .observed(let version):
            return version.map { "Herramientas instaladas (\($0))" } ?? "Instalación confirmada por el usuario"
        case .pendingVerification, .unknown:
            return "Estado pendiente de comprobar"
        }
    }
}

/// Normalises any guest report into a status. QMP only describes QEMU devices
/// and must never be treated as evidence of a Windows driver installation.
public struct DeviceDetectionService: Sendable {
    public init() {}

    public func normalize(_ report: GuestDriverReport?) -> GuestToolsStatus {
        guard let report else { return .pendingVerification }
        if let version = report.guestToolsVersion, !version.isEmpty {
            return .observed(version: version)
        }
        if !report.installedDriverFamilies.isEmpty {
            return .observed(version: nil)
        }
        return .pendingVerification
    }
}

/// Represents availability and version of guest tools (plan §8 `GuestToolsManager`).
public struct GuestToolsManager: Sendable {
    private let detection = DeviceDetectionService()

    public init() {}

    public func status(
        report: GuestDriverReport?,
        userConfirmed: Bool = false,
        hardwareChanged: Bool = false
    ) -> GuestToolsStatus {
        if hardwareChanged { return .unknown }
        if userConfirmed && report == nil { return .observed(version: nil) }
        return detection.normalize(report)
    }
}

/// Stage of the guided Windows installation / driver flow (plan §9).
public enum WindowsInstallationPhase: String, Codable, CaseIterable, Sendable {
    case preparingMedia
    case driversAvailable
    case requiresGuestAction
    case pendingVerification
    case completed
}

public struct AssistantStep: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var detail: String
    public var isAutomatic: Bool

    public init(id: String, title: String, detail: String, isAutomatic: Bool) {
        self.id = id
        self.title = title
        self.detail = detail
        self.isAutomatic = isAutomatic
    }
}

public struct WindowsInstallationPlan: Equatable, Sendable {
    public var phase: WindowsInstallationPhase
    public var guestToolsStatus: GuestToolsStatus
    public var expectedDevices: [HardwareDeviceProfile]
    public var readiness: DriverReadiness
    public var steps: [AssistantStep]
    public var warnings: [String]
    public var driverMediaIDs: [UUID]
}

/// Coordinates medium preparation, installation steps and post-install states
/// without claiming automatic detection of Windows Setup (plan §8
/// `WindowsInstallationAssistant`, §9 "Durante la instalación").
public struct WindowsInstallationAssistant: Sendable {
    private let compatibility: HardwareCompatibilityManager
    private let drivers: VirtIODriverManager
    private let tools: GuestToolsManager

    public init(
        compatibility: HardwareCompatibilityManager = HardwareCompatibilityManager(),
        drivers: VirtIODriverManager,
        tools: GuestToolsManager = GuestToolsManager()
    ) {
        self.compatibility = compatibility
        self.drivers = drivers
        self.tools = tools
    }

    public func plan(
        for definition: VMDefinition,
        installingFromISO: Bool = false,
        report: GuestDriverReport? = nil,
        userConfirmed: Bool = false,
        hardwareChanged: Bool = false
    ) -> WindowsInstallationPlan {
        let devices = compatibility.expectedDevices(for: definition)
        let readiness = drivers.readiness(for: definition, architecture: definition.guest.architecture)
        let status = tools.status(report: report, userConfirmed: userConfirmed, hardwareChanged: hardwareChanged)
        let attached = Set(definition.additionalISOs ?? [])
        let readyMediaIDs = readiness.matchedRecords.values.map(\.id)
        let mediaAttached = readyMediaIDs.allSatisfy { attached.contains($0) }

        let phase: WindowsInstallationPhase
        if !readiness.isReady {
            phase = .preparingMedia
        } else if case .observed = status, !installingFromISO {
            phase = .completed
        } else if mediaAttached {
            phase = installingFromISO ? .requiresGuestAction : .driversAvailable
        } else {
            phase = .preparingMedia
        }

        var steps: [AssistantStep] = []
        if !readiness.isReady {
            steps.append(AssistantStep(
                id: "media.missing",
                title: "Preparar medio de controladores VirtIO",
                detail: "Añada una ISO oficial de virtio-win con binarios ARM64 para: " +
                    readiness.missingFamilies.map(\.displayName).joined(separator: ", ") + ".",
                isAutomatic: false
            ))
        } else {
            steps.append(AssistantStep(
                id: "media.mount",
                title: mediaAttached ? "Medio de controladores disponible" : "Montar ISO de controladores",
                detail: mediaAttached
                    ? "La ISO de controladores se adjuntará al iniciar la VM."
                    : "Adjunte la ISO de controladores en Dispositivos antes de instalar Windows.",
                isAutomatic: mediaAttached
            ))
            if readiness.requiredFamilies.contains(.netKVM) {
                steps.append(AssistantStep(
                    id: "setup.netkvm",
                    title: "Instalar NetKVM durante Windows Setup",
                    detail: "En la pantalla de selección de controladores, browse a la carpeta NetKVM\\arm64 del medio USB. " +
                        "Windows Setup no instala los INF automáticamente al montar la ISO.",
                    isAutomatic: false
                ))
            }
            if readiness.requiredFamilies.contains(.viostor) {
                steps.append(AssistantStep(
                    id: "setup.viostor",
                    title: "Instalar viostor durante Windows Setup",
                    detail: "Si el disco VirtIO no aparece, cargue viostor\\arm64 desde el medio de controladores.",
                    isAutomatic: false
                ))
            }
            steps.append(AssistantStep(
                id: "post.confirm",
                title: "Comprobar estado dentro de Windows",
                detail: "Abra Administrador de dispositivos y confirme que no hay «Unknown Device» para el hardware configurado. " +
                    "THISVIRT no puede confirmarlo desde QMP.",
                isAutomatic: false
            ))
        }

        var warnings = compatibility.profile(for: definition.guest).warnings
        if !readiness.missingFamilies.isEmpty {
            warnings.append("No hay un medio local compatible con ARM64 para: " +
                readiness.missingFamilies.map(\.displayName).joined(separator: ", ") + ".")
        }
        if hardwareChanged {
            warnings.append("El hardware cambió; el estado anterior del invitado ya no es válido.")
        }

        return WindowsInstallationPlan(
            phase: phase,
            guestToolsStatus: status,
            expectedDevices: devices,
            readiness: readiness,
            steps: steps,
            warnings: warnings,
            driverMediaIDs: readiness.matchedRecords.values.map(\.id).sorted()
        )
    }
}
