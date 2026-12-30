# HimaDash — Navegador, Radares y Bitácora para Royal Enfield Himalayan 450 (iOS)

Aplicación **100% nativa para iOS 17+ (Swift / SwiftUI / MapKit / SwiftData / VideoToolbox)** pensada específicamente para la **Royal Enfield Himalayan 450**.

Combina:
- **Navegación tipo Waze** con rutas alternativas, conteo de radares por ruta, tráfico, búsqueda rápida de nafta/taller/gomería y alertas por voz en español (`es-AR`).
- **Alertas de radares híbridas**:
  - Descarga directa de **OpenStreetMap (Overpass API)** por zona.
  - **Importación de archivos `.gpx` y `.csv`** (compatible con *Proyecto Mapear*, *Radares Argentina*, *Garmin POI*, *iGO Speedcam*).
  - **Pack Demo Argentina** precargado para probar al instante.
  - **Reportes propios** con botón flotante grande para guantes (radar fijo, móvil, control policial, fotomulta semáforo, peligro/ripio, lomo de burro).
- **Proyección en el Tripper Dash TFT redondo de la Himalayan 450**:
  - Pila completa **K1G/UDP (puerto 2002)** + codificación por hardware **H.264 VideoToolbox** + empaquetado **RTP RFC 6184 (puerto 5000)**.
  - **Simulador integrado del tablero redondo TFT** dentro del iPhone con **4 modos**: *Mapa*, *Giros*, *Brújula Off-Road*, y *Telemetría/Radar*, más anillo de alerta rojo/ámbar y joystick virtual del manillar.
- **Bitácora y Mapa Global de todas tus rutas**:
  - Grabación GPS manual o **Auto-Rec** en segundo plano con compresión **LZFSE** y simplificación **Douglas-Peucker**.
  - **Mapa Global** donde se dibujan **todos tus recorridos juntos** con filtros por terreno (*Ruta, Ciudad, Ripio, Montaña, Viaje*).
  - Vista de detalle con **mapa coloreado por velocidad**, slider de **replay**, gráficos de velocidad y altitud (`Charts`) y **exportación GPX**.

---

## Actualizaciones con 1 toque (SideStore / AltStore Source)

Para recibir todas las mejoras sin volver a bajar zips ni conectar cables, agregá el **Source oficial de HimaDash** una sola vez:

```text
https://raw.githubusercontent.com/fmederos1989/HimaDash/main/apps.json
```

### En **SideStore** *(recomendado — sin Mac ni cable)*
1. Abrí **SideStore → Sources → `+`** y pegá la URL de arriba.
2. Instalá **HimaDash** desde el Source (o si ya la tenés instalada desde antes, actualizá encima con el mismo Bundle ID `com.himadash.app`).
3. Cada vez que se publique una mejora, te va a aparecer **Update** en SideStore (y un aviso discreto dentro de HimaDash → **Mi Hima → Actualizaciones**), conservando tus rutas, radares y ajustes.

### En **AltStore**
1. Abrí **AltStore → Sources → `+`** y pegá la misma URL.
2. Instalá o actualizá **HimaDash** con un toque cuando esté conectado tu AltServer.

---

## Compilar e instalar en iPhone desde Windows (sin Mac)

El proyecto usa **XcodeGen** (`project.yml`) y soporta **Codemagic** (recomendado si GitHub Actions tiene cola) y **GitHub Actions**.

### Opción rápida sin cola: Codemagic (Mac mini M2 gratis)
1. Entrá a [codemagic.io](https://codemagic.io) e iniciá sesión con tu cuenta de **GitHub**.
2. Tocá **Add application** → elegí **`fmederos1989/HimaDash`** (Codemagic detecta automáticamente [codemagic.yaml](codemagic.yaml)).
3. Elegí el workflow **`himadash-unsigned-ipa`** (`Build Unsigned IPA (Fast - Mac mini M2)`) y tocá **Start new build**.
4. En ~3 minutos vas a poder descargar **`HimaDash-Unsigned.ipa`** directo desde **Artifacts** (también tenés **`himadash-test-and-ipa`** si querés correr los tests unitarios antes).

### Opción alternativa: GitHub Actions

### 1. Subir el proyecto a GitHub
En PowerShell dentro de esta carpeta (`AppHima450`):
```powershell
git init
git add .
git commit -m "HimaDash v1.0 para Himalayan 450"
git branch -M main
git remote add origin https://github.com/fmederos1989/HimaDash.git
git push -u origin main
```

### 2. Descargar el `.ipa` compilado en la nube
1. Entrá a tu repositorio en GitHub → pestaña **Actions**.
2. Abrí el workflow **Build Unsigned IPA (HimaDash)** (se ejecuta solo al hacer `push`, o podés lanzarlo con **Run workflow**).
3. Al finalizar en verde (~3–5 min), abajo en **Artifacts** descargá **`HimaDash-Unsigned-IPA`** y descomprimilo para obtener **`HimaDash-Unsigned.ipa`**.

### 3. Instalar en tu iPhone (gratis)
Podés instalarlo usando cualquiera de estas herramientas gratuitas desde Windows:
- **AltStore / SideStore** *(recomendado)*: conectá tu iPhone, instalá AltServer en Windows, abrí AltStore → *My Apps* → `+` → seleccioná `HimaDash-Unsigned.ipa`.
- **Sideloadly**: arrastrá `HimaDash-Unsigned.ipa`, ingresá tu Apple ID y tocá *Start*.
- *(Opcional)* **TestFlight**: si tenés cuenta Apple Developer paga, el workflow `.github/workflows/release-testflight.yml` ya está listo para subir directo a TestFlight configurando los Secrets listados en ese archivo.

---

## Cómo conectar con el Tripper Dash de la Himalayan 450

1. Encendé el contacto de tu Himalayan 450.
2. Mantené el **joystick izquierdo** hacia la **DERECHA** durante ~3 segundos hasta que el tablero active su punto Wi-Fi.
3. En el iPhone, andá a **Ajustes → Wi-Fi** y unite a la red `RE_xxxx` (la contraseña de fábrica suele ser `12345678`).
4. Volvé a **HimaDash → pestaña Tablero** y tocá **CONECTAR Y PROYECTAR**.
5. Si tu versión de firmware requiere cifrado RSA en el handshake K1G, entrá al icono de ajustes arriba a la derecha y cargá tu clave pública PEM en la sección *Handshake K1G / RSA*.

> **Tip:** Podés probar toda la app sin la moto desde **Navegar → Buscar → "Ruta Demo con Radares (CABA)" → Simular**, y luego pasarte a la pestaña **Tablero** para ver el Tripper Dash redondo en tiempo real con giros, alertas de radar y el joystick virtual.

---

## Estructura del Proyecto

- `project.yml` — Especificación XcodeGen (cero dependencias externas).
- `.github/workflows/` — Pipelines CI para tests + `.ipa` sin firmar (y plantilla TestFlight).
- `HimaDash/Models/` — `RideRoute`, `SpeedCamera`, `TrackPoint`, modelos de navegación y Tripper Dash.
- `HimaDash/Services/` — GPS + simulador, voz TTS `es-AR`, motor de radares, Overpass OSM, import/export GPX/CSV, grabadora, navegación MapKit y pila Tripper Dash (`K1GProtocolCodec`, `RTPH264Packetizer`, `H264HardwareEncoder`, `TripperDashRenderer`, `TripperDashManager`).
- `HimaDash/Views/` — Interfaz SwiftUI oscura ("Hanle Black & Himalayan Gold") en 4 pestañas.
- `HimaDash/Resources/SampleData/argentina_sample_radars.gpx` — Pack inicial de radares de ejemplo en Argentina.
- `HimaDashTests/` — Tests unitarios para geometría, codec LZFSE, GPX/CSV, alertas de radar y protocolo K1G/RTP.
