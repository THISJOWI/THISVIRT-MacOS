# THISVIRT — Plan técnico de hardware y controladores Windows

## 1. Resumen ejecutivo

Mantener NVMe y USB como hardware de instalación predeterminado, incorporar un selector de NIC y ofrecer un asistente de controladores adaptado a Windows ARM64.

La implementación presenta una NIC `virtio-net-pci` fija. Windows necesita un controlador compatible para utilizarla. Montar la ISO VirtIO permite acceder a los archivos, pero no instala automáticamente el controlador.

Priorizar conectividad inicial fiable, instalación guiada de NetKVM y una futura opción de rendimiento VirtIO.

Alcance de la investigación: inspección estática del repositorio y documentación técnica consultada. No se ejecutó una instalación de Windows. La compatibilidad real de cada combinación de NIC, firmware y versión de Windows sigue pendiente de validación.

## 2. Arquitectura actual

### Backend de Windows

El punto central es `macos/Packages/AppleBackend/Sources/AppleBackend/WindowsQEMU.swift`.

| Componente | Implementación encontrada |
|---|---|
| Emulador | `qemu-system-aarch64` |
| Aceleración | HVF, `-machine virt,accel=hvf`, `-cpu host` |
| Firmware | EDK2 de Homebrew, código de solo lectura y variables EFI por VM |
| Pantalla | `ramfb` |
| USB | `qemu-xhci`, `usb-kbd`, `usb-tablet` |
| Disco | `nvme` conectado a un backend RAW |
| NIC | Constante `virtio-net-pci` |
| Red | `-netdev user`, con modos NAT o desconectado |
| Instalador | ISO conectada mediante `usb-storage` |
| ISO adicionales | `usb-storage` mediante `additionalISOURLs` |
| Control del proceso | QMP por stdin/stdout |
| Registro | `qemu.log` dentro del paquete de la VM |

`WindowsQEMU.start()` construye los argumentos directamente. No existe en esa función selección por arquitectura de invitado, modelo de NIC o controlador de almacenamiento.

`updateNetworkAttachments()` modifica el estado del enlace de adaptadores existentes. Incorporar o eliminar adaptadores requiere reinicio según las restricciones actuales del backend.

### Modelo y aplicación

| Archivo | Responsabilidad |
|---|---|
| `macos/Packages/Domain/Sources/Domain/VMDefinition.swift` | Define `Architecture`, `GuestProfile`, `DiskAttachment`, `StorageController` y `NetworkAdapter`. |
| `macos/Packages/Application/Sources/Application/VMCreationCoordinator.swift` | Crea discos NVMe para Windows y cambia el arranque de ISO a disco al completar la instalación. |
| `macos/Packages/Application/Sources/Application/ArtifactResolution.swift` | Resuelve rutas de imágenes y discos. |
| `macos/Packages/Installation/Sources/Installation/ISOCatalog.swift` | Registra referencias a ISO existentes. |
| `macos/Packages/Devices/Sources/Devices/DevicePlanner.swift` | Decide cuándo aplicar cambios en vivo o tras reiniciar. |
| `macos/Packages/Application/Sources/Application/DeviceChangeCoordinator.swift` | Coordina cambios de dispositivos. |
| `macos/App/Composition.swift` | Selecciona `WindowsQEMU` para Windows y resuelve las ISO adicionales. |
| `macos/App/CreationWizardView.swift` | Ofrece Windows 11 ARM64 experimental y advierte de la instalación manual de NetKVM. |
| `macos/App/DevicesView.swift` | Gestiona adaptadores, ISO adicionales y opciones de almacenamiento. |

### Hallazgos confirmados

1. La NIC está fijada a VirtIO. `NetworkAdapter` representa el modo de conexión, pero carece de modelo de hardware.
2. El catálogo registra archivos y QEMU los presenta al invitado. El montaje de ISO no instala drivers.
3. `DevicesView` permite seleccionar NVMe o VirtIO Block, mientras que `WindowsQEMU.start()` presenta siempre `nvme`. La selección VirtIO no se refleja en ese backend.
4. El soporte Windows actual es ARM64. El ejecutable y firmware están orientados a AArch64. La existencia de `Architecture` no implica que Windows x64 esté implementado.
5. No se configuran explícitamente SMBIOS o tablas ACPI propias en los argumentos inspeccionados. QEMU y el firmware determinan la plataforma expuesta.
6. No se crean dispositivos VirtIO GPU, RNG, Balloon o Serial en los argumentos actuales.
7. No se observó un agente Windows integrado en el flujo de arranque descrito.

`macos/WINDOWS-CONSOLE.md` describe NAT mediante una NIC USB. El código inspeccionado utiliza VirtIO PCI. Conviene actualizar esa documentación al implementar los cambios.

### Backend alternativo

`macos/Packages/AppleBackend/Sources/AppleBackend/VZConfigurationBuilder.swift` pertenece al backend de Apple Virtualization. Su configuración de discos y red no gobierna la ejecución de `WindowsQEMU`. Las mejoras específicas de Windows deben entrar por la frontera QEMU sin alterar el comportamiento de Linux y macOS.

## 3. Causas probables

| Síntoma | Causa | Estado |
|---|---|---|
| NIC desconocida | NetKVM ausente o incompatible con el invitado | Probable |
| NIC visible sin conexión | Controlador ausente, enlace desconectado o configuración de red del invitado | Requiere diagnóstico |
| ISO montada sin instalación | No existe un flujo automático de instalación | Confirmado en el código inspeccionado |
| Driver rechazado | Paquete para otra arquitectura, versión o identificador de dispositivo | Posible |
| Disco no cambia al seleccionar VirtIO | El backend genera NVMe independientemente del selector | Confirmado |
| Dispositivos desconocidos adicionales | Pueden corresponder a dispositivos PCI o ACPI diferentes de la NIC | Sin confirmar |

Para determinar la causa de cada dispositivo se necesita su identificador de hardware, código de estado y versión del sistema invitado. La etiqueta «Unknown Device» por sí sola resulta insuficiente.

## 4. QEMU y VirtIO en Windows

Windows relaciona identificadores de hardware con entradas de archivos INF. Los identificadores PCI incluyen fabricante, dispositivo y, según el caso, subsistema y revisión. La coincidencia también depende de la arquitectura y de las reglas de selección de Windows.

PCI y PCIe describen la conexión del dispositivo a la plataforma. VirtIO define una interfaz paravirtualizada que puede exponerse mediante PCI. Cambiar el transporte o la variante puede cambiar los identificadores y las condiciones de compatibilidad. QEMU ofrece variantes transicionales y no transicionales para varios dispositivos.

| Dispositivo | Driver Windows | Aplicación en THISVIRT |
|---|---|---|
| VirtIO Net | NetKVM | NIC actual; prioridad alta |
| VirtIO Block | viostor | Opcional para discos |
| VirtIO SCSI | vioscsi | Alternativa futura para varios discos |
| Balloon | Balloon | Gestión de memoria; requiere integración del host |
| Serial | vioserial | Canal para servicios del invitado |
| RNG | viorng | Opcional cuando se configure el dispositivo |
| GPU | viogpu | Requiere evaluar controlador y presentación gráfica |
| Input | vioinput | Opcional; actualmente se utiliza USB |
| NVMe | Controlador incluido en Windows compatible | Disco predeterminado actual |
| QEMU Guest Agent | Servicio del invitado | Integración futura mediante canal apropiado |
| SPICE Guest Tools | Componentes de integración SPICE | Útiles si se incorpora un frontend SPICE |

VirtIO-Win distribuye paquetes para distintas versiones y arquitecturas. Un directorio para Windows 11 no garantiza que contenga binarios ARM64 para todos los dispositivos. Comprobar cada paquete concreto.

### Arquitecturas

- Windows 11 ARM64 es el objetivo inmediato. Microsoft contempla crear VM ARM64 en Apple Silicon. La disponibilidad de controladores ARM64 es específica del dispositivo.
- Windows 10 x64 y Windows 11 x64 requieren un backend x86_64 distinto. En Apple Silicon, la emulación de CPU x86_64 mediante TCG tendrá características de rendimiento diferentes de HVF.
- La emulación de aplicaciones x64 en Windows ARM no convierte un controlador de kernel x64 en un controlador ARM64.

La existencia de código fuente ARM64 tampoco demuestra que una ISO publicada incluya todos los controladores necesarios. La matriz de compatibilidad debe derivarse de los paquetes distribuidos y las pruebas.

### Pantalla

Mantener `ramfb` como base durante la instalación. QEMU documenta limitaciones de compatibilidad de `virtio-gpu-pci` con la implementación UEFI GOP de Windows ARM64. La instalación de viogpu por sí sola no garantiza aceleración gráfica.

## 5. Comparativa de NIC

La instalación local consultada dispone de QEMU 11.0.0 y anuncia `virtio-net-pci`, `e1000`, `e1000e` y `rtl8139`. Esto confirma disponibilidad en ese ejecutable. El funcionamiento con cada invitado sigue pendiente de pruebas.

| Modelo | Windows x64 | Windows ARM64 | Rendimiento esperado | Uso |
|---|---|---|---|---|
| VirtIO Net | Requiere NetKVM cuando no está instalado | Requiere NetKVM ARM64 compatible | Generalmente alto | Perfil de rendimiento |
| Intel E1000 | Soporte incluido en algunas versiones y variantes | Soporte nativo sin confirmar | Moderado | Compatibilidad x64 a validar |
| Intel E1000e | Depende del identificador y de la versión de Windows | Soporte nativo sin confirmar | Moderado | Alternativa experimental |
| Realtek RTL8139 | Compatibilidad histórica amplia | Soporte sin confirmar | Bajo, modelo de 100 Mb/s | Recuperación para invitados antiguos |
| Intel E1000 variantes adicionales | Depende del modelo | Sin confirmar | Moderado | Evitar ampliar el selector inicial |

Los modelos emulados consumen recursos del host al reproducir hardware. VirtIO reduce parte de ese trabajo mediante una interfaz diseñada para virtualización. La diferencia real depende de carga, backend y controlador.

### Decisión recomendada

Windows ARM64:

1. Conservar VirtIO como opción funcional cuando exista NetKVM ARM64 validado.
2. Evaluar primero E1000 y E1000e como alternativas de instalación.
3. Elegir una NIC emulada predeterminada únicamente si Windows ARM64 la reconoce de forma nativa en las pruebas.
4. Si ninguna cumple esa condición, ofrecer VirtIO con preparación automática del medio de drivers.

Windows x64 futuro: evaluar E1000 como candidato de compatibilidad y VirtIO como opción de rendimiento. La decisión final debe basarse en pruebas de instalación limpia.

No hay evidencia suficiente para declarar E1000 o E1000e una solución universal para ARM64.

## 6. Gestión de controladores

### A. Biblioteca de medios VirtIO

Crear un catálogo independiente del catálogo genérico de ISO. Cada entrada debería registrar versión y origen, ruta local y tamaño, arquitecturas y versiones Windows presentes, familias de drivers, identificadores compatibles, resultado de validación de compatibilidad y disponibilidad sin conexión.

La distribución oficial VirtIO-Win distingue canales estable y más reciente. Seleccionar una versión concreta permite reproducir las pruebas. Reconocer una ISO aportada por el usuario mediante su contenido, evitando depender exclusivamente del nombre del archivo.

Para descargas futuras, contemplar procedencia, integridad, firmas aceptadas por Windows y actualizaciones controladas. La validación criptográfica y la política de distribución requieren revisión especializada independiente.

### B. Instalación de Windows

Primera entrega: montar automáticamente la ISO VirtIO como medio adicional cuando el perfil requiera NetKVM u otro controlador. El backend ya admite ISO adicionales por USB.

Windows Setup puede incorporar drivers mediante un archivo de respuestas con `Microsoft-Windows-PnpCustomizationWinPE`. Los controladores destinados al sistema instalado pueden incorporarse durante el procesamiento de la imagen. Las rutas deben resolverse sin asumir una letra de unidad fija.

Segunda entrega: evaluar un medio de respuestas separado con selección por arquitectura. Generar `Autounattend.xml` únicamente para perfiles probados y con consentimiento para automatizar la instalación.

Alternativa avanzada: integrar drivers en imágenes offline mediante DISM en un entorno Windows compatible. Distinguir `boot.wim` e `install.wim`, sus índices y los drivers necesarios en cada fase. No modificar la ISO original del usuario.

El montaje de un medio no garantiza que Windows instale automáticamente todos sus INF. El asistente debe ofrecer un camino explícito de continuación cuando sea necesario.

### C. Después de instalar Windows

Windows dispone de Driver Store y PnPUtil para incorporar paquetes e instalar los que coincidan con dispositivos presentes. Windows mantiene su selección según las reglas de clasificación de drivers.

Flujo propuesto:

1. Mostrar el medio de controladores correspondiente.
2. Ofrecer un instalador oficial compatible, cuando exista para la arquitectura.
3. Como alternativa, guiar al usuario por la instalación de los INF necesarios.
4. Confirmar el resultado dentro del invitado.
5. Solicitar reinicio cuando Windows lo indique.

QEMU Guest Agent requiere instalación dentro del invitado y un canal configurado. No puede detectar el estado de Windows antes de estar disponible. SPICE Guest Tools incluye componentes orientados a SPICE, que el frontend actual no utiliza.

QMP informa sobre QEMU y sus dispositivos, pero no confirma que Windows haya instalado un driver. El estado del invitado debe aparecer como desconocido hasta recibir información válida desde Windows o una confirmación del usuario.

## 7. Comparación con VMware y VirtualBox

VMware Tools y VirtualBox Guest Additions combinan controladores y servicios instalados dentro del invitado. VirtualBox ofrece montaje del medio, instalación y actualización de Guest Additions, incluida integración de dispositivos y funciones de escritorio.

THISVIRT debería ofrecer estas capacidades de experiencia:

- Hardware inicial compatible con el instalador.
- Medio de herramientas disponible desde la creación.
- Instalación guiada con pocos pasos.
- Estado de componentes y necesidad de reinicio.
- Actualizaciones opcionales y versiones identificables.

La integración de escritorio puede incorporarse después de estabilizar red y almacenamiento.

## 8. Arquitectura propuesta

Los siguientes nombres son componentes nuevos propuestos.

| Componente | Responsabilidad |
|---|---|
| `HardwareCompatibilityManager` | Seleccionar perfiles de hardware según arquitectura, versión Windows y resultados de pruebas. |
| `VirtIODriverManager` | Relacionar dispositivos con familias de drivers y paquetes compatibles. |
| `DriverISOManager` | Localizar, registrar y gestionar medios locales y su disponibilidad. |
| `DeviceDetectionService` | Normalizar información obtenida del invitado cuando exista una integración disponible. |
| `GuestToolsManager` | Representar disponibilidad y versión de herramientas del invitado. |
| `WindowsInstallationAssistant` | Coordinar preparación de medios, pasos del instalador y estados de la experiencia. |

### Integración

```text
SwiftUI
  └─ WindowsInstallationAssistant
       ├─ HardwareCompatibilityManager
       ├─ VirtIODriverManager
       └─ DriverISOManager
            └─ Resolución de artefactos existente
                 └─ WindowsQEMU
```

`WindowsQEMU` debe seguir siendo responsable de traducir una definición resuelta a argumentos QEMU. La selección de perfiles y la administración de medios deben mantenerse fuera de la construcción de argumentos.

### Modelo de datos

Ampliar `NetworkAdapter` con un modelo de NIC opcional y una política de selección. La migración de VM existentes debe preservar VirtIO como comportamiento efectivo para no cambiar hardware de manera inesperada.

Separar modelo de NIC, modo de conexión, estado de driver y disponibilidad del medio. El catálogo de hardware debe incluir identificadores esperados y versiones QEMU probadas. Las propiedades del dispositivo pueden variar según el modelo y su variante.

## 9. Experiencia de usuario

### Creación de VM

Mostrar una opción principal «Compatibilidad automática» y una sección avanzada con modelo de red. Indicar arquitectura Windows seleccionada, hardware previsto, disponibilidad de controladores y necesidad de preparar un medio adicional.

### Durante la instalación

Mostrar estados como «Preparando medios», «Controladores disponibles» y «Se requiere una acción en Windows». No anunciar detección automática de Windows Setup hasta disponer de una señal fiable. Inicialmente identificar la fase por el flujo de instalación iniciado por el usuario.

### Después de instalar

Incluir una tarjeta «Herramientas de Windows» con dispositivos esperados, información disponible y una acción para abrir el medio correspondiente.

Si no existe comunicación con el invitado, mostrar «Estado pendiente de comprobar». Una ISO montada no demuestra que la instalación haya terminado.

### VM existentes

Ofrecer revisión de compatibilidad sin cambiar automáticamente NIC ni controlador de arranque. Un cambio de modelo puede crear una nueva instancia de dispositivo en Windows y alterar la configuración de red del invitado.

## 10. Roadmap

| Fase | Objetivo y cambios | Complejidad | Criterio de aceptación |
|---|---|---|---|
| 1. Base verificable | Corregir discrepancia del selector NVMe/VirtIO, documentar argumentos reales y registrar modelos disponibles. | Baja | La UI refleja el hardware que se ejecuta. |
| 2. Modelos NIC | Ampliar `NetworkAdapter`, persistencia y generación de argumentos en `WindowsQEMU`. Añadir selector avanzado. | Media | VM antiguas conservan NIC; cada modelo seleccionado aparece en QEMU. |
| 3. Medios VirtIO | Incorporar catálogo específico, detección de ISO y montaje automático mediante `additionalISOs`. | Media | Una VM nueva recibe el medio correcto sin selección repetida. |
| 4. Asistente Windows | Integrar preparación y pasos posteriores a la instalación. Evaluar respuestas automatizadas por perfil. | Media-alta | Instalación limpia completada con intervención mínima documentada. |
| 5. Estado del invitado | Evaluar canal VirtIO Serial y QEMU Guest Agent para información disponible. | Alta | La UI distingue estado observado, pendiente y desconocido. |
| 6. Ampliación | Investigar x86_64 mediante backend separado y controladores VirtIO opcionales. | Alta | Cada perfil anunciado supera su matriz de pruebas. |

### Dependencias y riesgos por fase

**Fase 1.** Dependencia mínima. Riesgo principal de interpretación de configuraciones existentes. Deshabilitar temporalmente opciones que el backend no aplica o implementar su traducción después de validar el flujo de arranque.

**Fase 2.** Requiere migración de datos y pruebas de argumentos. `DevicePlanner` debe tratar cambios de modelo como cambios que requieren reinicio. Riesgo de pérdida temporal de conectividad al cambiar de NIC.

**Fase 3.** Depende de medios oficiales disponibles y compatibilidad real por arquitectura. Debe funcionar con medios locales y sin Internet. La retirada de un medio debe respetar referencias de otras VM.

**Fase 4.** Depende de Windows Setup y de la validación de cada perfil. Riesgo de diferencias entre ediciones y versiones de Windows. Mantener un camino interactivo cuando la automatización no esté disponible.

**Fase 5.** Requiere servicios dentro del invitado y canal compatible. QEMU Guest Agent no proporciona necesariamente toda la información específica de drivers requerida. Evaluar un mecanismo de consulta del invitado antes de prometer diagnóstico completo.

**Fase 6.** TCG x86_64 implica un perfil de rendimiento diferente. Requiere pruebas separadas de firmware, arranque, CPU y dispositivos.

## 11. Archivos concretos

| Archivo existente | Modificación prevista |
|---|---|
| `macos/Packages/Domain/Sources/Domain/VMDefinition.swift` | Modelo de NIC y valores compatibles con manifiestos anteriores. |
| `macos/Packages/Domain/Sources/Domain/Validation.swift` | Validar combinaciones admitidas. |
| `macos/Packages/AppleBackend/Sources/AppleBackend/WindowsQEMU.swift` | Traducir modelos y respetar almacenamiento soportado. |
| `macos/Packages/Application/Sources/Application/VMCreationCoordinator.swift` | Preparar perfiles y referencias de medios. |
| `macos/Packages/Application/Sources/Application/ArtifactResolution.swift` | Resolver medios adicionales cuando corresponda. |
| `macos/Packages/Devices/Sources/Devices/DevicePlanner.swift` | Clasificar cambios de hardware que requieren reinicio. |
| `macos/Packages/Installation/Sources/Installation/ISOCatalog.swift` | Evaluar reutilización del catálogo existente para medios administrados. |
| `macos/App/CreationWizardView.swift` | Incorporar compatibilidad automática y preparación de drivers. |
| `macos/App/DevicesView.swift` | Selector de NIC, estado y acciones de recuperación. |
| `macos/App/Composition.swift` | Componer servicios y exponer estados a SwiftUI. |
| `macos/WINDOWS-CONSOLE.md` | Sincronizar documentación con hardware real. |

Los nuevos servicios pueden ubicarse inicialmente en `Installation` y `Application`, siguiendo las responsabilidades existentes. Decidir la ubicación final según las dependencias entre paquetes para evitar ciclos.

## 12. Plan de pruebas

### Pruebas automatizadas

- Decodificación de manifiestos anteriores sin modelo de NIC.
- Traducción determinista de modelos a argumentos QEMU.
- Preservación de MAC e identificadores al reiniciar.
- Cambio de modelo clasificado como reinicio requerido.
- Resolución de medios presentes, ausentes y compartidos.
- Selección de drivers por arquitectura y dispositivo.
- Correspondencia entre selector de almacenamiento y argumentos reales.
- No regresión de las rutas Linux y macOS.

Los paquetes existentes `DomainTests`, `DevicesTests`, `ApplicationTests` y `AppleBackendTests` proporcionan puntos de integración para estas pruebas.

### Matriz de invitados

| Escenario | Win 11 ARM64 | Win 11 x64 | Win 10 x64 |
|---|---|---|---|
| Instalación limpia | Prioridad 1 | Backend futuro | Backend futuro |
| VirtIO con ISO | Prioridad 1 | Futuro | Futuro |
| NIC Intel emulada | Prioridad 1 | Futuro | Futuro |
| Sin ISO VirtIO | Prioridad 1 | Futuro | Futuro |
| Sin Internet | Prioridad 1 | Futuro | Futuro |
| Actualización de VM existente | Prioridad 1 | Futuro | Futuro |
| Reinicio y persistencia | Prioridad 1 | Futuro | Futuro |

### Evidencias de aceptación

Para cada combinación registrar versión Windows, versión QEMU, firmware, modelo, identificadores observados, versión del driver y resultado.

Verificar:

1. Arranque desde ISO y posteriormente desde disco.
2. Disco visible durante Windows Setup.
3. NIC identificada y conexión NAT funcional.
4. Ausencia de dispositivos desconocidos atribuibles al hardware configurado y soportado.
5. Persistencia después de dos reinicios.
6. Recuperación con medios locales.
7. Ausencia de cambios involuntarios en VM migradas.

Un dispositivo desconocido ajeno a los periféricos previstos debe quedar registrado para investigación.

## 13. Riesgos y recomendación final

Los principales riesgos son la disponibilidad desigual de drivers ARM64, la compatibilidad variable de NIC emuladas, los cambios de hardware en VM existentes y las diferencias entre versiones de QEMU y firmware.

Ruta de menor impacto:

1. Corregir primero la discrepancia del almacenamiento.
2. Validar NIC Intel con Windows 11 ARM64.
3. Incorporar modelos persistentes y conservar las VM existentes.
4. Automatizar la preparación y el montaje de VirtIO.
5. Añadir instalación guiada y estados verificables.
6. Evaluar Guest Agent y automatización avanzada después.

La NIC predeterminada definitiva depende de una prueba real de instalación limpia en ARM64. Hasta obtenerla, conviene conservar el comportamiento actual y presentar la preparación del driver como parte del asistente.

No se realizaron pruebas de invitado durante esta investigación. Las conclusiones de compatibilidad y rendimiento requieren la matriz experimental indicada.

## Referencias

- [QEMU — plataforma ARM virt](https://www.qemu.org/docs/master/system/arm/virt.html)
- [QEMU — emulación de dispositivos](https://www.qemu.org/docs/master/system/device-emulation.html)
- [QEMU — red](https://www.qemu.org/docs/master/system/devices/net.html)
- [QEMU — notas Windows y ARM64](https://www.qemu.org/docs/master/system/whpx.html)
- [QEMU Guest Agent](https://www.qemu.org/docs/master/interop/qemu-ga.html)
- [VirtIO-Win](https://github.com/virtio-win/kvm-guest-drivers-windows)
- [Distribución de ISO VirtIO-Win](https://github.com/virtio-win/virtio-win-pkg-scripts)
- [Instalador VirtIO Guest Tools](https://github.com/virtio-win/virtio-win-guest-tools-installer)
- [Microsoft — identificadores PCI](https://learn.microsoft.com/en-us/windows-hardware/drivers/install/identifiers-for-pci-devices)
- [Microsoft — modelos INF](https://learn.microsoft.com/en-us/windows-hardware/drivers/install/inf-models-section)
- [Microsoft — ISO ARM](https://learn.microsoft.com/en-us/windows/arm/iso)
- [Microsoft — emulación en Arm](https://learn.microsoft.com/en-us/windows/arm/apps-on-arm-x86-emulation)
- [Microsoft — drivers durante Setup](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/add-device-drivers-to-windows-during-windows-setup?view=windows-11)
- [Microsoft — imágenes offline](https://learn.microsoft.com/en-us/windows-hardware/manufacture/desktop/add-and-remove-drivers-to-an-offline-windows-image?view=windows-11)
- [Microsoft — PnPUtil](https://learn.microsoft.com/en-us/windows-hardware/drivers/devtest/pnputil-command-syntax)
- [Oracle — Guest Additions](https://docs.oracle.com/en/virtualization/virtualbox/7.2/user/guestadditions.html)
- [Broadcom — instalación de VMware Tools](https://knowledge.broadcom.com/external/article/338008/upgrade-windows-guest-os-from-windows-se.html)
