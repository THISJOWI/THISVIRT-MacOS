# THISVIRT — Hardware y controladores Windows: referencia implementada

Este documento registra el hardware que `WindowsQEMU` realmente pasa a QEMU,
los componentes añadidos para gestionar controladores y lo que permanece
pendiente de validación en invitado. El plan completo está en
`THISVIRT-hardware-drivers.md`.

## 1. Argumentos QEMU generados

Constructo puro y testeable: `WindowsQEMUArguments.build` en
`Packages/AppleBackend/Sources/AppleBackend/WindowsQEMUArguments.swift`.

| Elemento | Argumentos |
|---|---|
| Plataforma | `-machine virt,accel=hvf -cpu host -smp <cpus> -m <MB>` |
| Firmware | `-drive if=pflash,format=raw,readonly=on,file=<edk2-code>` y `-drive if=pflash,format=raw,file=<efi/qemu-variables.fd>` |
| Pantalla y USB | `-device ramfb -device qemu-xhci -device usb-kbd -device usb-tablet` |
| Monitor | `-display none -qmp stdio -serial none -net none` |
| ISO de arranque | `-drive if=none,id=install,...,media=cdrom,readonly=on,...` + `-device usb-storage,drive=install,bootindex=1` |
| ISOs adicionales | `extraISO<n>` + `-device usb-storage,drive=extraISO<n>` |
| Disco NVMe | `-drive if=none,id=d<n>,format=raw,file=<raw>` + `-device nvme,drive=d<n>,serial=THISVIRT<n>,bootindex=<n+2>` |
| Disco VirtIO Block | Igual que arriba, pero `-device virtio-blk-pci,drive=d<n>,serial=THISVIRT<n>,bootindex=<n+2>` |
| NIC | `-netdev user,id=n<n>` + `-device <modelo>,id=nic<n>,netdev=n<n>[,mac=<MAC>]` |

`adapterDevices` devuelve el mapa `UUID -> nic<n>` para `set_link` por QMP.
No se generan dispositivos VirtIO GPU, RNG, Balloon, Serial ni canal Guest Agent.

## 2. Modelos de NIC

Definidos en `Domain/HardwareCatalog.swift` y persistidos en
`NetworkAdapter.model` (con `NetworkAdapter.selectionPolicy`).

| `NICModel` | `-device` | PCI esperado | Driver Windows ARM64 | Estado |
|---|---|---|---|---|
| `.virtio` (predeterminado) | `virtio-net-pci` | `1af4:1000` | NetKVM ARM64 | Requiere driver; comportamiento conservado |
| `.e1000` | `e1000` | `8086:100e` | Ninguno conocido | Emulado, sin validar en ARM64 |
| `.e1000e` | `e1000e` | `8086:10f5` | Ninguno conocido | Emulado, sin validar en ARM64 |
| `.rtl8139` | `rtl8139` | `10ec:8139` | Ninguno conocido | 100 Mb/s, recuperación; sin validar en ARM64 |

No hay evidencia suficiente para declarar E1000/E1000e compatibles de forma
nativa con Windows ARM64. La elección definitiva de NIC predeterminada exige
una instalación limpia real (plan §5 y §13).

## 3. Persistencia y migración

- `VMDefinition.currentSchemaVersion = 2`.
- `ManifestMigrator.version1ToVersion2` fija `model = "virtio"` y
  `selectionPolicy = "manual"` en los adaptadores de manifiestos v1, de modo
  que una VM existente nunca cambia de hardware PCI al actualizar.
- Si un manifiesto anterior se decodifica sin migrar, `NetworkAdapter.model`
  es `nil` y `effectiveNICModel` devuelve `.virtio`.
- Cambiar `model` o `macAddress` se clasifica en `DevicePlanner` como
  *Next Boot*; `WindowsQEMU.updateNetworkAttachments` rechaza cambios de modelo
  en caliente. Cambiar el controlador de disco también requiere reinicio.

## 4. Catálogo de medios de controladores

`Installation/DriverISOCatalog.swift` implementa:

- `VirtIOISOInspector`: lee el descriptor de volumen ISO 9660 y recorre los
  directorios para detectar familias (`NetKVM`, `viostor`, `vioscsi`,
  `Balloon`, `vioserial`, `viorng`, `viogpu`, `vioinput`, Guest Tools,
  QEMU Guest Agent), arquitecturas (`arm64`, `amd64`, `x86`), versiones de
  Windows (`w10`, `w11`, `2k22`, …), versión `0.1.xxx` y canal. No depende
  del nombre del archivo.
- `DriverISOManager`: catálogo JSON independiente en
  `Application Support/ThisVirt/DriverISOs/driver-catalog.json`; cada entrada
  comparte el UUID con `ISOCatalog` para que `additionalISOs` se resuelva por
  la ruta existente. Sin descargas de red: funciona completamente sin conexión.
  `syncWithISOCatalog()` reconoce ISOs previamente añadidas; `unregister` se
  niega a retirar un medio referenciado por cualquier VM.
- `VirtIODriverManager`: relaciona NIC/controlador con familias requeridas y
  selecciona únicamente medios con binarios `arm64` (priorizando canal estable
  y versión más alta). Un directorio `w11/amd64` no satisface ARM64.

## 5. Perfiles, asistente y estado del invitado

- `HardwareCompatibilityManager`: perfil «Compatibilidad automática» para
  Windows ARM64 (VirtIO Net + NVMe), resuelto a un modelo concreto al crear
  la VM para que cambios futuros de perfil no alteren su hardware.
- `VMCreationCoordinator`: monta automáticamente el medio ARM64 adecuado como
  ISO adicional al crear una VM Windows si el perfil requiere NetKVM/viostor
  y el usuario no desactiva la opción. Las VM existentes no se modifican.
- `WindowsInstallationAssistant` / `GuestToolsManager` / `DeviceDetectionService`:
  coordinan pasos de preparación e instalación. Sin comunicación desde
  Windows, el estado se muestra como «Estado pendiente de comprobar»; QMP
  describe dispositivos de QEMU, nunca la instalación de un INF en el invitado.

## 6. UI

- **Asistente de creación**: opción principal «Compatibilidad automática»,
  disponibilidad del medio ARM64 sin conexión y sección avanzada con selector
  de modelo NIC y avisos de validación.
- **Dispositivos / Settings**: selector de modelo de NIC por adaptador,
  revisión de compatibilidad sin cambios automáticos, y pestaña
  «Windows Tools» con dispositivos esperados, PCI ID, familias de drivers,
  pasos guiados, registro de ISO y confirmación del estado del invitado.

## 7. Estado de las fases del plan

| Fase | Estado en código |
|---|---|
| 1. Base verificable | Implementada: traducción real de `nvme`/`virtio-blk-pci`, documentación de argumentos, catálogo de modelos |
| 2. Modelos NIC | Implementada: `NICModel`, `NICSelectionPolicy`, migración v1→v2, `WindowsQEMUArguments`, `DevicePlanner`, selector |
| 3. Medios VirtIO | Implementada: `DriverISOManager` con inspección ISO 9660, detección por contenido, montaje automático, retirada respetando referencias |
| 4. Asistente Windows | Implementada: perfiles, pasos, estados y UI; sin `Autounattend.xml` ni DISM (requieren validación por perfil y consentimiento) |
| 5. Estado del invitado | Modelo de estado honesto (`unknown` / `pendingVerification` / `observed`); **sin** canal VirtIO Serial / QEMU Guest Agent |
| 6. Ampliación x86_64 y VirtIO opcional | **Pendiente**: requiere backend x86_64 separado y matriz de pruebas |

## 8. Matriz de evidencia pendiente

No se ejecutó ninguna instalación de Windows durante esta implementación.
Antes de cambiar la NIC predeterminada o anunciar compatibilidad, registrar
para cada combinación: versión de Windows, versión de QEMU, firmware, modelo,
identificadores PCI observados, versión del driver y resultado.

Comprobar en invitado:

1. Arranque desde ISO y posteriormente desde disco.
2. Disco visible durante Windows Setup.
3. NIC identificada y NAT funcional.
4. Ausencia de «Unknown Device» atribuible al hardware configurado.
5. Persistencia tras dos reinicios.
6. Recuperación con medios locales y sin Internet.
7. Ausencia de cambios involuntarios en VM migradas desde esquema 1.
