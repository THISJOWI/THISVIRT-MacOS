# THISVIRT · Plan técnico de portapapeles bidireccional

## 1. Resumen ejecutivo

Recomiendo comenzar con Linux sobre Apple Virtualization.framework usando el adaptador SPICE de Apple y el agente spice-vdagent del escritorio invitado. Apple documenta esta integración desde macOS 13; el mínimo del proyecto es macOS 26. La evidencia disponible confirma la API, todavía no una transferencia real en THISVIRT. No hace falta desarrollar un agente propio ni leer NSPasteboard desde la aplicación para esta ruta.

Windows utiliza un backend QEMU independiente y requiere otra integración. macOS invitado queda pendiente de una prueba específica de versiones y agente. El plan separa estas entregas.

## 2. Arquitectura actual

Inspección de `macos/`, sus fuentes Swift, manifiestos de paquetes, configuración XcodeGen, pruebas y documentación. Las rutas siguientes son relativas a `macos/`.

- `App/ThisVirtApp.swift` y `App/Composition.swift` componen la interfaz y servicios. La fábrica de runtime en `AppEnvironment` selecciona `WindowsQEMU` para Windows y `VZConfigurationBuilder` + `VZMachine` para los demás invitados.
- `Packages/Domain/Sources/Domain/VMDefinition.swift` define la configuración persistente. `Packages/Persistence/Sources/Persistence/VMRepository.swift` carga y guarda manifiestos.
- `Packages/Application/Sources/Application/VMLifecycleCoordinator.swift` carga runtimes y serializa comandos por VM. `Packages/AppleBackend/Sources/AppleBackend/VZRuntime.swift` posee la VM y usa una cola serial para acceder a ella. Los callbacks comunican estados.
- `VZConfigurationBuilder.swift`, en el mismo directorio, construye plataforma, almacenamiento, red, consola, gráficos, carpetas y USB. Su método `configureConsole` crea un puerto virtio marcado como consola y lo conecta a un archivo de registro si existe una URL. No es un canal de portapapeles. La asignación actual de `consoleDevices` reemplaza la colección.
- `Packages/Console/Sources/Console/ConsoleHostView.swift` presenta `VZVirtualMachineView`; `App/ConsoleFullScreenWindow.swift` gestiona pantalla completa. La vista transmite entradas de teclado y ratón. No se encontró integración explícita de portapapeles.
- `Packages/AppleBackend/Sources/AppleBackend/WindowsQEMU.swift` lanza qemu-system-aarch64 con HVF, ramfb, USB de entrada y QMP por stdin/stdout. QMP administra el proceso y los dispositivos. `Packages/Console/Sources/Console/QEMUConsoleView.swift` presenta capturas y traduce entradas. `WINDOWS-CONSOLE.md` declara que el portapapeles aún no está disponible.
- `Packages/AppleBackend/Sources/LinuxBootSpike/LinuxBootSpike.swift` es un ejecutable de prueba separado. La evidencia documentada de Rocky fue de arranque, sin validación de escritorio instalado.

No se encontró un agente invitado propio, un puente NSPasteboard, ni configuración SPICE de portapapeles en las fuentes inspeccionadas. Las carpetas virtiofs y los adaptadores de red existentes no proporcionan sincronización de portapapeles. El proyecto usa Swift, SwiftUI, AppKit, Swift Package Manager, Virtualization.framework y SQLite para persistencia.

## 3. Tecnologías disponibles

- Virtio-serial / consola virtio: transporte de puertos. Apple expone `VZVirtioConsoleDeviceConfiguration` y el attachment específico `VZSpiceAgentPortAttachment`. El transporte por sí solo no interpreta formatos de portapapeles.
- SPICE Clipboard: Apple implementa el lado anfitrión mediante `sharesClipboard`. Linux necesita `spice-vdagent` y una sesión gráfica compatible. Apple y UTM muestran la configuración real del puerto.
- Virtio-vsock: `VZVirtioSocketDeviceConfiguration` permite comunicación por puertos con el invitado. Requeriría un agente de sesión y protocolo de aplicación propios. Se reserva para necesidades que SPICE no cubra.
- QEMU Guest Agent: servicio de administración del invitado por un canal propio, habitualmente virtio-serial. Su catálogo RPC no equivale a un agente de portapapeles de escritorio.
- QEMU Guest Tools: término ambiguo. Los controladores virtio, el agente QEMU y las herramientas SPICE son componentes distintos. Para portapapeles QEMU interesa el agente SPICE y un frontend compatible.
- TCP/Unix: transportes genéricos. TCP depende de la red del invitado; un socket Unix del host necesita un puente para ser accesible desde el invitado. Ninguno resuelve por sí solo la integración con la sesión gráfica.
- AppKit `NSPasteboard.general` y `changeCount`: útiles si se implementa un puente propio. El contador cambia con la propiedad del pasteboard y no constituye una notificación universal de cada copia. Para la vía Apple/SPICE se delega esta tarea al framework.

## 4. Comparativa

| Alternativa | Encaje | Decisión |
|---|---|---|
| Apple SPICE + agente Linux | API documentada y backend existente | Primera opción |
| Virtio-serial genérico | Transporte disponible, sin semántica de escritorio | Evitar protocolo propio inicialmente |
| Virtio-vsock | API Apple disponible; soporte invitado por verificar | Reserva |
| QEMU Guest Agent | Administración de VM | No usar para portapapeles |
| SPICE en QEMU | UTM lo utiliza con frontend SPICE | Evaluar sustitución o integración del frontend Windows |
| TCP / Unix | Requiere puente y agente adicional | Sin ventaja demostrada para el MVP |
| NSPasteboard + agente propio | Control de formatos a costa de mantenimiento | Solo si aparece una limitación comprobada |

Parallels documenta un componente de sincronización incluido en Parallels Tools. VMware Fusion documenta VMware Tools para las funciones de integración. Sus protocolos internos no se han verificado. UTM publica tanto su arquitectura QEMU/SPICE como el código de configuración Apple. En este último añade un dispositivo de consola con un puerto SPICE separado.

## 5. Solución recomendada

Añadir una preferencia por VM para compartir portapapeles, inicialmente desactivada hasta habilitación explícita. Definir la preferencia como opcional para que los manifiestos antiguos sigan cargando. El nombre del campo y su ubicación son propuestas pendientes de revisar con el esquema real.

En `VZConfigurationBuilder`, construir el dispositivo SPICE para Linux cuando esté habilitado. Crear `VZSpiceAgentPortAttachment`, activar `sharesClipboard`, asignar al puerto el nombre `spiceAgentPortName`, mantener `isConsole = false` y añadir su dispositivo a `consoleDevices`. Preservar el dispositivo de registro existente mediante agregación. Validar la configuración antes de iniciar la VM. El cambio requiere reconstruir la configuración con la VM detenida.

El invitado instala el paquete de su distribución y ejecuta el componente de sesión correspondiente. Presentar en la interfaz instrucciones y estado «configurado; agente sin verificar» hasta disponer de una comprobación real. No inferir disponibilidad del agente a partir de que la VM esté en ejecución.

## 6. Diagrama de arquitectura

```mermaid
flowchart LR
  A[Portapapeles macOS] <--> B[Virtualization.framework]
  B <--> C[VZSpiceAgentPortAttachment]
  C <--> D[Puerto virtio console]
  D <--> E[spice-vdagent en Linux]
  E <--> F[Portapapeles del escritorio]
  G[VZConfigurationBuilder] --> C
  H[VMLifecycleCoordinator] --> G
```

El diagrama representa la solución propuesta. El canal y el agente de portapapeles aún no están configurados en THISVIRT.

## 7. Protocolo de comunicación

Para el MVP, usar el protocolo SPICE que gestiona Apple. No añadir mensajes JSON, identificadores propios ni un segundo monitor del portapapeles sobre el mismo canal. El agente y el framework coordinan las ofertas y solicitudes de contenido. Verificar empíricamente la ausencia de rebotes, incluyendo copias repetidas del mismo texto.

```mermaid
sequenceDiagram
  participant H as macOS / framework
  participant G as Agente Linux
  participant C as Escritorio invitado
  H->>G: Oferta de contenido disponible
  G->>H: Solicitud del formato
  H-->>G: Contenido
  G->>C: Publicación local
  C->>G: Nueva selección
  G->>H: Oferta de contenido disponible
  H->>G: Solicitud del formato
  G-->>H: Contenido
```

El flujo es conceptual y omite detalles de mensajes del protocolo. THISVIRT controla el estado de la VM y la preferencia; la semántica de intercambio queda en la integración nativa. Al detener o suspender, no crear sesiones paralelas. Comprobar reanudación y restauración en pruebas reales. Si en el futuro se adopta un protocolo propio, habrá que especificar versión, origen, identificador de sesión y revisión, confirmaciones, expiración y política de conflictos antes de implementarlo.

## 8. Compatibilidad por sistema operativo

| Invitado | Situación |
|---|---|
| Linux ARM64 | Ruta documentada por Apple. Requiere escritorio y spice-vdagent. X11 es el primer objetivo; Wayland depende del compositor y versión del agente. Una consola de texto no es un escritorio con portapapeles. |
| macOS ARM64 | UTM documenta soporte con host e invitado macOS 15+ y herramientas invitadas. No se ha verificado el agente con las imágenes IPSW de THISVIRT. Requiere prueba separada y evaluación de distribución de herramientas. |
| Windows ARM64 | Backend QEMU/HVF actual con ramfb y sin cliente SPICE. QMP no es un canal de portapapeles. UTM ofrece una referencia con frontend SPICE; compatibilidad del agente y controladores ARM64 pendiente de pruebas. |
| x86_64 | Fuera del alcance actual del host Apple Silicon según la documentación del proyecto. |

En Linux, X11 distingue CLIPBOARD y PRIMARY. No sincronizar PRIMARY por defecto. Wayland depende de las interfaces que exponga el compositor y de si el agente opera mediante XWayland. Probar aplicaciones Wayland nativas y XWayland por separado.

### Formatos

- Texto plano primero. Probar Unicode, emoji, saltos de línea, texto vacío y contenido grande. UTF-8 es una representación útil para pruebas; conservar el contenido sin normalización destructiva.
- RTF: macOS ofrece tipos RTF y RTFD; Windows y Linux pueden exponer representaciones distintas. Verificar qué anuncia cada agente y conservar texto plano como alternativa. RTFD con adjuntos queda fuera del primer alcance.
- Imágenes: probar PNG y conversiones desde TIFF o DIB según el invitado. Medir dimensiones y memoria descomprimida. Apple documenta imágenes para Linux mediante SPICE.
- HTML: comprobar tipos MIME y diferencias de fragmentos por aplicación. Ofrecer texto plano alternativo cuando el agente lo permita. El soporte real requiere pruebas.
- Archivos y formatos privados: una referencia a una ruta local no transfiere el archivo. Posponer hasta definir una experiencia independiente; virtiofs ya cubre carpetas compartidas en el backend Apple.

## 9. Rendimiento y ciclo de vida

Evitar un temporizador propio de NSPasteboard cuando el framework gestione el portapapeles. Medir CPU y memoria en reposo y durante transferencias. En pruebas, fijar un tamaño objetivo inicial de 1 MiB para texto y registrar el comportamiento por encima de ese umbral. Este objetivo de prueba no implica que la API Apple permita imponer un límite. Si se necesitan límites exigibles y el adaptador no los expone, esa limitación debe resolverse antes de prometerlos.

Al apagar la VM no almacenar ni reproducir contenido anterior. Tras reanudar, verificar si se restablece el intercambio y si hay cambios concurrentes. Con varias VMs, comprobar interferencias entre adaptadores que comparten el pasteboard del host; considerar habilitar una sola VM a la vez si las pruebas revelan conflictos. Evitar registrar contenido del portapapeles.

El análisis de seguridad específico del canal y los controles contra accesos no autorizados queda fuera de este informe. Requiere una revisión especializada independiente antes de la distribución.

## 10. Roadmap

### Fase 1 · Infraestructura

Objetivo: configurar SPICE para Linux y conservar la consola de registro. Modificar `VZConfigurationBuilder.swift` y pruebas de `VZConfigurationBuilderTests.swift`. Si se incluye preferencia persistente, modificar `VMDefinition.swift` y pruebas de codificación y migración. Crear una función privada de configuración en el builder. Dependencias: framework Apple y paquete invitado spice-vdagent. Dificultad media. Riesgo principal: reemplazar la colección de consolas o incompatibilidad con la configuración de VM. Aceptación: validación VZ con y sin log y con la opción activada y desactivada; manifiestos antiguos cargan.

### Fase 2 · Texto

Objetivo: validar ambos sentidos en un escritorio Linux instalado. Modificar la interfaz de detalles de VM en `App/VMDetailView.swift` y la composición si se necesita exponer la preferencia. No crear un agente propio. Dependencia: sesión gráfica y agente activo. Dificultad media. Riesgos: sesión no compatible, diferencias de teclado y rebotes. Aceptación: copiar y pegar desde aplicaciones host y guest en ambos sentidos, Unicode y saltos de línea; sin oscilación después de una copia. Probar consola integrada y pantalla completa.

### Fase 3 · Robustez

Objetivo: cubrir pausa, reanudación, apagado, restauración y ausencia del agente. Modificar `VZRuntime.swift` y `VMLifecycleCoordinator.swift` solo si se requiere estado observable adicional; preferir reutilizar eventos existentes. Añadir pruebas de ciclo de vida en los paquetes correspondientes. Dificultad media-alta. Riesgos: restauración de dispositivos y conflictos entre VMs. Aceptación: sin actividad tras apagar, reanudación funcional o estado de indisponibilidad visible, pruebas de memoria y CPU documentadas. No prometer detección del agente si el framework no la expone.

### Fase 4 · Formatos y otros invitados

Objetivo: ampliar matriz RTF, imágenes y HTML según capacidad comprobada. Primero crear una matriz de pruebas manuales por aplicación y formato. No añadir conversiones en host si el framework ya las realiza. Evaluar macOS invitado y Windows/QEMU como entregas independientes. Para Windows estudiar `WindowsQEMU.swift` y `QEMUConsoleView.swift` antes de seleccionar frontend. Dificultad alta para Windows y macOS. Dependencias: agentes, escritorio, controladores y distribución compatibles. Aceptación: cada formato anunciado tiene pruebas bidireccionales y alternativa de texto cuando corresponda.

## 11. Archivos y componentes afectados

| Archivo existente | Cambio previsto |
|---|---|
| `Packages/AppleBackend/Sources/AppleBackend/VZConfigurationBuilder.swift` | Configurar el puerto SPICE sin perder el log |
| `Packages/AppleBackend/Tests/AppleBackendTests/VZConfigurationBuilderTests.swift` | Pruebas de configuración |
| `Packages/Domain/Sources/Domain/VMDefinition.swift` | Preferencia opcional, si se persiste |
| `App/VMDetailView.swift` | Control e instrucciones de uso |
| `App/Composition.swift` | Conectar preferencia con carga de VM si procede |
| `Packages/AppleBackend/Sources/AppleBackend/WindowsQEMU.swift` | Solo investigación posterior para Windows |
| `Packages/Console/Sources/Console/QEMUConsoleView.swift` | Solo si cambia la presentación QEMU |

No se requieren archivos nuevos para el adaptador mínimo. Se proponen pruebas adicionales de manifiestos en el paquete Domain y un procedimiento de prueba manual en documentación. Sus nombres definitivos se decidirán al implementar. No se propone un paquete independiente para una configuración pequeña.

## 12. Riesgos y cuestiones abiertas

1. Falta un invitado Linux instalado con escritorio para validar ida y vuelta; el smoke existente no demuestra esta función.
2. Verificar si VZ permite combinar el dispositivo de registro y el de SPICE en la configuración concreta.
3. Verificar versiones de agente, compositor y distribución. La instalación del paquete no garantiza funcionamiento en toda sesión.
4. macOS invitado requiere un IPSW compatible y una prueba de herramientas de sesión.
5. Windows requiere validar el frontend y el agente. La presencia de ramfb no demuestra compatibilidad de portapapeles.
6. Comprobar el comportamiento de guardado y restauración con el dispositivo añadido. Si cambia la configuración, considerar compatibilidad de checkpoints existentes.

## 13. Referencias

- [Apple: Linux gráfico y portapapeles](https://developer.apple.com/documentation/virtualization/running-gui-linux-in-a-virtual-machine-on-a-mac)
- [Apple: VZSpiceAgentPortAttachment](https://developer.apple.com/documentation/virtualization/vzspiceagentportattachment)
- [Apple: NSPasteboard](https://developer.apple.com/documentation/AppKit/NSPasteboard)
- [Apple: changeCount](https://developer.apple.com/documentation/appkit/nspasteboard/changecount)
- [Apple: virtio socket](https://developer.apple.com/documentation/virtualization/vzvirtiosocketdeviceconfiguration)
- [UTM: configuración Apple, código](https://github.com/utmapp/UTM/blob/main/Configuration/UTMAppleConfigurationVirtualization.swift)
- [UTM: arquitectura](https://github.com/utmapp/UTM/blob/main/Documentation/Architecture.md)
- [UTM: portapapeles](https://docs.getutm.app/guest-support/sharing/clipboard/)
- [UTM: invitados macOS](https://docs.getutm.app/guest-support/macos/)
- [UTM: agente invitado](https://github.com/utmapp/vd_agent)
- [QEMU: Guest Agent](https://www.qemu.org/docs/master/interop/qemu-ga.html)
- [QEMU: protocolo Guest Agent](https://www.qemu.org/docs/master/interop/qemu-ga-ref.html)
- [Parallels: Shared Clipboard](https://kb.parallels.com/hk/6910/)
- [VMware Fusion Pro 13: manual](https://techdocs2-prod.adobecqms.net/content/dam/broadcom/techdocs/us/en/pdf/vmware/desktop-hypervisors/fusion/vmware-fusion-pro-13.pdf)
- [Microsoft: API de portapapeles](https://learn.microsoft.com/en-us/windows/win32/dataxchg/using-the-clipboard)

La investigación inicial se basó en inspección estática y documentación pública.

## 14. Estado de implementación (2026-12-29)

Queda implementada la infraestructura del lado anfitrión (Fase 1) y el control de preferencia (Fase 2, parte de app):

- `VMDefinition.sharesClipboard: Bool?`: opcional, `nil` equivale a desactivado. No requiere subir `schemaVersion` ni migrations: los manifiestos v1 y v0 siguen cargando sin el campo.
- `VZConfigurationBuilder.configureConsole` agrega el dispositivo SPICE (`VZSpiceAgentPortAttachment` con `sharesClipboard = true`, puerto con `name = spiceAgentPortName` y `isConsole = false`) para invitados Linux, preservando el dispositivo de registro existente. Emite una advertencia (`sharesClipboard`) si se activa para otro invitado, sin aplicarlo.
- `App/VMDetailView.swift` muestra el interruptor por VM, el estado «Configured; guest agent not verified» y las instrucciones de `spice-vdagent`. `AppEnvironment.setClipboardSharing` persiste el cambio mediante `DeviceChangeCoordinator.stageForNextBoot`; surte efecto al reconstruir la configuración en el próximo arranque.
- `DevicePlanner` clasifica el cambio como `restartRequired`. Al incrementar la revisión del manifiesto, los checkpoints anteriores quedan marcados como incompatibles, igual que para cualquier otro cambio de configuración.
- Verificado en host real con binario firmado con `com.apple.security.virtualization`: `build()` y `validate()` de VZ pasan con las cuatro combinaciones (activado/desactivado × con/sin log), y un manifiesto heredado real carga con `sharesClipboard == nil`. Pruebas de paquetes y `xcodebuild test` pasan.

Pendiente para declarar la función operativa: comprobar copiar/pegar en ambos sentidos con una VM Linux con escritorio instalado y `spice-vdagent` activo (Fase 2/3), ampliar formatos y evaluar macOS/Windows invitados (Fase 4), y la revisión de seguridad independiente indicada en §9.
