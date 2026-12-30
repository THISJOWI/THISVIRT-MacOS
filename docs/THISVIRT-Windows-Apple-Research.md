# THISVIRT: viabilidad de Windows 11 ARM64 en Apple Virtualization

## 1. Resumen ejecutivo

**Decisión: mantener QEMU como backend de Windows.** La API pública permite construir una máquina ARM con EFI, almacenamiento y gráficos Virtio, pero no hay evidencia suficiente de que Windows 11 ARM64 complete instalación y escritorio sobre esa plataforma. No se ha ejecutado Windows en esta investigación. La incertidumbre decisiva es la combinación de firmware/plataforma, exposición de la GPU y controlador gráfico de Windows; también falta demostrar TPM 2.0 y conectividad. No se ha demostrado una imposibilidad física del escritorio.

Es posible presentar una vista gráfica con VZVirtualMachineView. Que Windows produzca píxeles útiles en ella depende del invitado y sus controladores. Un controlador viogpu ARM64 existente no demuestra que acepte la identidad PCI y las funciones ofrecidas por Apple. No hay un dispositivo RAMFB configurable equivalente al que usa hoy QEMU en THISVIRT.

## 2. Arquitectura actual y mapa de código

Rutas relativas a macos/. La inspección se centra en el código fuente y excluye productos de compilación.

| Componente | Responsabilidad observada |
|---|---|
| Packages/Domain/Sources/Domain/VMDefinition.swift, HardwareCatalog.swift, RuntimeState.swift | Modelo persistente, dispositivos y estados; los modelos de NIC incluyen opciones propias de QEMU. |
| App/Composition.swift: makeRuntime | Selecciona WindowsQEMU para Windows; para los demás construye VZConfigurationBuilder y VZMachine. |
| Packages/AppleBackend/Sources/AppleBackend/VZConfigurationBuilder.swift | build/validate/buildValidated y configurePlatform, configureStorage, configureNetwork, configureGraphics, configureUSB, configureConsole, configureShares. |
| Mismo directorio, VZRuntime.swift | VZMachine implementa VMRuntime y ConsoleAttachable; serializa acceso a la VM, comunica eventos y conecta la vista en el hilo principal. |
| Mismo directorio, WindowsQEMU.swift y WindowsQEMUArguments.swift | Proceso QEMU, QMP, entrada, captura de pantalla y dispositivos. virt con HVF, RAMFB, USB y discos NVMe o Virtio Block. |
| Mismo directorio, VZArtifactFactories.swift | Crea almacén EFI y examina imágenes de restauración de macOS. |
| Packages/Application/Sources/Application/VMCreationCoordinator.swift y ArtifactResolution.swift | Preparación de la VM y resolución de disco, ISO y ruta EFI. |
| Packages/Application/Sources/Application/VMLifecycleCoordinator.swift | Coordina runtimes y expone consola Windows ligada a WindowsQEMU. |
| Packages/Console/Sources/Console/ConsoleHostView.swift y QEMUConsoleView.swift | Vista VZ y framebuffer QEMU separados; teclado, foco y presentación. |
| Packages/Storage/Sources/Storage/BundleLayout.swift y BundleTransfer.swift | Estructura del paquete y transferencias de archivos. |
| Packages/AppleBackend/Sources/AppleBackend/VZMachine+Checkpoints.swift y Packages/Application/Sources/Application/CheckpointCoordinator.swift | Estado VZ mediante validateSaveRestoreSupport, saveMachineState y restoreMachineState; manifiesto asociado a revisión y discos. |
| Packages/Networking/Sources/Networking/VmnetCoordinator.swift | Coordinación de redes vmnet; las conexiones se entregan al backend. |
| Packages/Installation/Sources/Installation/HardwareCompatibilityManager.swift, VirtIODriverManager.swift y WindowsInstallationAssistant.swift | Perfil de hardware, selección de medios de controladores y planificación de instalación. |
| Packages/AppleBackend/Sources/AppleBackend/VZCapabilityProvider.swift | Declara Windows ARM64 no disponible por falta de verificación. |

El constructor VZ contempla .windows, pero la composición de producción no lo usa. configurePlatform asigna EFI y deja platform sin asignación explícita: revisar la exigencia del SDK de usar VZGenericPlatformConfiguration con EFI. El constructor presenta todas las ISO como bloques Virtio, y siempre crea NIC Virtio aunque el modelo de dominio permita E1000. No trasladar las afirmaciones del perfil QEMU a VZ. La configuración de gráficos no macOS usa un scanout Virtio 1024×768 y dispositivos USB de entrada. El runtime maneja tamaño y foco; la vista no proporciona por sí sola un driver al invitado.

## 3. SDK y plataforma

Host observado: arm64, macOS 27.3.1 (26C91); proyecto declara mínimo macOS 26.0. Se inspeccionaron los headers instalados en el SDK de Xcode. Las versiones siguientes son mínimos declarados por los headers, no garantía para Windows.

| API | Disponibilidad / alcance |
|---|---|
| VZVirtualMachine, VZVirtualMachineConfiguration, VZVirtualMachineView | Runtime, configuración y vista; validación del host no prueba arranque del invitado. |
| VZEFIBootLoader, VZEFIVariableStore | macOS 13; EFI y variables persistentes. El header exige plataforma genérica para EFI. |
| VZGenericPlatformConfiguration | macOS 12; plataforma genérica y machineIdentifier persistente desde 13. |
| VZMacPlatformConfiguration | Plataforma Mac con modelo e identidad propios; destinada a macOS. |
| VZLinuxBootLoader | Carga directa de kernel Linux; no sirve para Windows. |
| VZVirtioGraphicsDeviceConfiguration | macOS 13; Virtio GPU, un scanout; conecta con VZVirtualMachineView. |
| VZVirtioBlockDeviceConfiguration, VZVirtioNetworkDeviceConfiguration | macOS 11; dispositivos Virtio de bloque y red. |
| VZNVMExpressControllerDeviceConfiguration | macOS 14; controlador NVMe, requiere plataforma genérica. |
| VZDiskImageStorageDeviceAttachment | macOS 11; archivo de disco con opciones de caché y sincronización. |
| VZUSBControllerConfiguration, VZXHCIControllerConfiguration | Controlador USB y variante XHCI; no instanciar la clase base para sustituir al controlador. |
| VZVirtioSocketDeviceConfiguration | Canal de sockets Virtio; requiere soporte del invitado; no se usa en el constructor actual. |
| VZUSBMassStorageDeviceConfiguration | macOS 13; alternativa a bloques Virtio para medios USB. |
| VZCustomVirtioDeviceConfiguration | macOS 27; permite implementar dispositivos Virtio propios. Apple lo describe para Linux; no aporta automáticamente un driver Windows ni una pantalla VZ. |

El SDK local incluye funciones de Secure Boot en VZEFIVariableStore desde macOS 27; no se debe afirmar que EFI carece de ellas. Su presencia no demuestra que una VM Windows cumpla todos los requisitos. No se encontró una API pública de TPM virtual en los headers de Virtualization examinados. La persistencia EFI no equivale a persistencia TPM.

Fuentes: [Apple: configuración](https://developer.apple.com/documentation/virtualization/vzvirtualmachineconfiguration), [EFI](https://developer.apple.com/documentation/virtualization/vzefibootloader), [gráficos](https://developer.apple.com/documentation/virtualization/vzvirtiographicsdeviceconfiguration), [vista](https://developer.apple.com/documentation/virtualization/vzvirtualmachineview), [plataforma genérica](https://developer.apple.com/documentation/virtualization/vzgenericplatformconfiguration), [WWDC26: dispositivos personalizados](https://developer.apple.com/videos/play/wwdc2026/224/). Los headers locales están en System/Library/Frameworks/Virtualization.framework/Headers dentro del SDK obtenido con xcrun --show-sdk-path.

## 4. Matriz de compatibilidad

| Elemento | Evidencia y estado |
|---|---|
| CPU ARM64 | Virtualización ARM disponible; Windows ARM64 es la arquitectura objetivo. No demuestra compatibilidad de plataforma. |
| EFI | API disponible; ISO ARM64 de Microsoft es arrancable en plataformas compatibles. Arranque Windows sobre VZ sin verificar. |
| TPM 2.0 | Requisito Windows 11; sin dispositivo TPM público identificado en VZ. No se ha demostrado cumplimiento. |
| Secure Boot | API EFI presente en SDK 27; cumplimiento Windows pendiente de validación. |
| Pantalla completa | VZVirtualMachineView presenta gráficos VZ. Virtio GPU existe; falta confirmar inicialización de Windows, coincidencia de driver y escritorio estable. |
| Resolución y 3D | Reconfiguración solicitada por host depende del invitado; no hay evidencia de aceleración DirectX Windows en esta API. |
| Teclado y ratón | USB HID configurado en el proyecto; verificar entrada real durante Setup y escritorio. |
| Disco | NVMe y Virtio Block disponibles. Windows dispone de controlador NVMe estándar en ediciones compatibles; verificar que Setup detecte el disco VZ. Virtio requiere coincidencia del driver. |
| ISO | Proyecto la expone como bloque Virtio, no como CD-ROM. Probar medio USB como alternativa pública si el firmware no reconoce el bloque. |
| Red | VZVirtioNetworkDeviceConfiguration y NAT disponibles. Windows necesita un driver compatible; DHCP y tráfico dependen de que la NIC funcione. |
| Estado y snapshots | VZ ofrece guardado condicionado a validateSaveRestoreSupport. No asumir soporte para Windows ni consistencia de discos sin coordinación. |

Fuente de requisitos e ISO: [Microsoft Windows 11 requirements](https://learn.microsoft.com/en-us/windows/whats-new/windows-11-requirements), [Windows Arm ISO](https://learn.microsoft.com/windows/arm/iso). Microsoft documenta Hyper-V sobre Windows ARM; ello no certifica Apple VZ.

## 5. Controladores

[virtio-win-pkg-scripts](https://github.com/virtio-win/virtio-win-pkg-scripts) empaqueta ISO y RPM; su README distingue builds estables y recientes y describe firmas. [Código de drivers](https://github.com/virtio-win/kvm-guest-drivers-windows) y [lista ARM64](https://github.com/virtio-win/kvm-guest-drivers-windows/blob/master/win11_arm64.ddf) muestran familias de controladores, entre ellas viostor y viogpu. [Distribución Fedora](https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/) es la referencia de descarga; el acceso directo no fue verificable desde el navegador en esta sesión.

La existencia de código o de un archivo de empaquetado no acredita un binario ARM64 firmado, instalado y compatible con VZ. Hay que contrastar identificadores de hardware del invitado con el INF de la versión concreta y arquitectura de los binarios. viostor corresponde a bloque, vioscsi a SCSI, NetKVM a red y viogpudo a pantalla de solo visualización; no son intercambiables. La pantalla básica de Windows puede servir si el firmware entrega un framebuffer compatible, lo cual tampoco se ha demostrado aquí. La instalación de drivers mediante medios auxiliares y el almacén de Windows debe quedar condicionada a coincidencia y aceptación por Windows. No prometer portapapeles ni carpetas compartidas: requieren integración específica del invitado. La detección actual de familias del proyecto no sustituye la comprobación de INF y binarios.

## 6. Proyectos y alternativas

| Proyecto | Evidencia |
|---|---|
| [UTM](https://github.com/utmapp/UTM) | Motor QEMU/HVF para Windows; Apple Virtualization para Linux/macOS. [Discusión del mantenedor](https://github.com/utmapp/UTM/discussions/7410). En THISVIRT el equivalente QEMU declara RAMFB, XHCI, USB y EFI explícitos. |
| [VirtualBuddy](https://github.com/insidegui/VirtualBuddy) | Virtualization para macOS y Linux; no documenta Windows sobre VZ. No extrapolar sus gráficos ni sus medios de restauración a Windows. |
| [Tart](https://github.com/openai/tart) | Virtualization para macOS y Linux en automatización; no aporta evidencia de instalación Windows. |

No se identificó en estas fuentes una prueba reproducible de Windows 11 completo sobre VZ. Los proyectos no documentan una matriz Windows de dispositivos VZ. Para QEMU, la configuración concreta y sus límites se encuentran en WindowsQEMUArguments.swift; usa HVF para CPU ARM, no emulación x86 de la CPU invitada.

1. VZ: menor coste de integración si supera la prueba. Dispositivos Virtio personalizados en 27 son una posibilidad de ingeniería, no un sustituto demostrado de GPU o TPM.
2. Hypervisor.framework: ofrece ejecución de CPU y exige aportar la plataforma, firmware y dispositivos necesarios. Coste alto; no recomendar un hipervisor completo propio.
3. QEMU con HVF: ruta existente, conserva firmware y dispositivos emulados. Mantener como alternativa mientras no haya evidencia VZ.
4. Otros motores comerciales: evaluar licencia e integración por separado; sus capacidades no prueban disponibilidad de APIs públicas equivalentes.

## 7. Plan por fases

### Fase 1: prueba aislada y criterio de parada

Preparar una aplicación macOS independiente con identidad y disco propios, una ISO ARM64 obtenida de Microsoft y medios de drivers de procedencia conocida. Usar VZGenericPlatformConfiguration, EFI persistente, disco NVMe, Virtio GPU, USB HID y red NAT. Comparar medio de instalación en bloque y USB. Registrar versión de macOS, SDK, ISO, hash de medios, dispositivos y resultado de validate(). Observar visualmente Setup, detección del disco, instalación, arranque desde disco y escritorio. Registrar identidad de dispositivos, driver gráfico y de red y resultado de conectividad. Comprobar requisitos de Windows por las vías normales. Si falta TPM o un componente indispensable, detener la integración y registrar el bloqueo. No considerar suficiente el estado running.

**Estado:** no se proporcionó una ISO ni se encontró una dentro del árbol del proyecto. No se ejecutó una instalación ni se creó una prueba de VM. La validación del escritorio, drivers y TPM sigue pendiente. Los pasos anteriores son un protocolo de aceptación, no resultados.

### Fase 2: integración condicionada

Modificar App/Composition.swift para seleccionar por motor persistido y conservar QEMU para máquinas existentes. Extender Domain/VMDefinition.swift con una selección compatible con manifiestos antiguos. Adaptar VZConfigurationBuilder.swift con plataforma genérica e identidad persistente, medios adecuados y hardware específico validado. Ampliar VZArtifactFactories.swift, BundleLayout.swift, ArtifactResolution.swift y BundleTransfer.swift para identidad y EFI. Generalizar ConsoleAttachable y ConsoleHostView para elegir la consola por runtime en vez de por sistema operativo; ajustar VMLifecycleCoordinator.swift. No migrar automáticamente discos existentes: firmware y dispositivos pueden impedir arranque.

### Fase 3: integración de invitado

Ampliar VirtIODriverManager.swift y WindowsInstallationAssistant.swift para comprobar arquitectura, INF, identificadores y versión de cada paquete. Separar perfiles QEMU y VZ. Mostrar al usuario dispositivos pendientes, estados de red y límites gráficos. Considerar portapapeles solo después de disponer de un canal y agente compatible. Archivos nuevos propuestos: AppleBackend/VZWindowsProfile.swift y Installation/WindowsVZDriverProfile.swift dentro de sus respectivos directorios Sources.

### Fase 4: aceptación

| Prueba | Criterio |
|---|---|
| Instalación limpia | Setup visible, disco detectado, instalación completada sin excepciones a requisitos. |
| Reinicio y apagado | Arranque desde disco sin ISO, apagado solicitado y estado coherente. |
| Pantalla y entrada | Escritorio usable, texto legible, teclado y puntero funcionales; cambios de tamaño observados. |
| Red | NIC reconocida, dirección DHCP y conectividad host/invitado según modo. |
| Persistencia | Reiniciar app y VM conserva disco, identidad y variables EFI. |
| Pausa y estado | Probar pausa y reanudación; guardar/restaurar solo si VZ confirma soporte y discos coinciden. |
| Recuperación | Error de medio o configuración visible; conservar datos y permitir reintento. |
| Rendimiento | Medir arranque, E/S, latencia y uso de CPU con igual carga y recursos en ambos motores. |

## 8. Conclusión

No hay demostración de sustitución de QEMU. La limitación comprobable de la API es la ausencia de TPM público identificado; la compatibilidad gráfica y del instalador es una incógnita experimental adicional. EFI, Virtio y una vista de host no bastan para afirmar soporte. La siguiente decisión depende de disponer de medios legítimos y ejecutar la fase 1 en el M4. Si el requisito es instalación estándar con todas las funciones exigidas y no se puede proporcionar TPM, la ruta VZ no satisface hoy ese criterio.
