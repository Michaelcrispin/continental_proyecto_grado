# 🚀 Guía Rápida para Levantar el Proyecto en una Nueva Computadora (AI-Ready)

> **Propósito de este archivo:** Permitir que un desarrollador o un agente de IA clone, configure, verifique y ejecute la app móvil **Continental Trufi 101–127** en una computadora nueva **en el menor tiempo posible y sin errores comunes**.

---

## ⚡ Resumen Express para la IA (Ejecutar en este orden)

Si eres un agente de IA levantando este proyecto por primera vez en una PC nueva, sigue **exactamente** estos pasos:

1. **Plataforma obligatoria:** Ejecutar siempre en **Android** (emulador Android o celular físico con depuración USB). **NO ejecutar en Windows Desktop ni Web/Chrome** (la app usa `sqflite`, `geolocator`, `flutter_compass`, `flutter_activity_recognition` y 3 `MethodChannel` nativos en Kotlin dentro de `MainActivity.kt`).
2. **No requiere configuración externa:**
   - ❌ No necesita archivo `.env`.
   - ❌ No necesita `google-services.json` ni Firebase.
   - ❌ No necesita servidor backend local ni Docker.
   - ❌ No necesita `build_runner` ni generación de código.
   - ✅ **Supabase** ya está configurado directamente por HTTP REST en `lib/services/supabase_sync_service.dart`.
   - ✅ **SQLite local** se crea y siembra automáticamente al abrir la app (`database_helper.dart` + `seed_data.dart`).
3. **Secuencia de comandos:**
   ```powershell
   git clone https://github.com/Michaelcrispin/continental_proyecto_grado.git
   cd continental_proyecto_grado
   flutter doctor
   flutter pub get
   flutter analyze lib
   flutter test
   flutter devices
   flutter run
   ```
4. **Si la PC nueva tiene 8 GB de RAM o menos**, antes de `flutter run` cambia `-Xmx8G` a `-Xmx3G` (o `-Xmx4G`) en `android/gradle.properties` para evitar que Gradle falle por falta de memoria.

---

## 1. Requisitos del Entorno (Versiones Verificadas)

Este proyecto fue probado y verificado sin errores con la siguiente configuración:

| Herramienta | Versión verificada | Notas importantes |
| :--- | :--- | :--- |
| **Flutter SDK** | `3.44.4` (channel `stable`) | Incluye Dart `3.12.2` |
| **Dart SDK** | `^3.12.2` (`pubspec.yaml`) | **Crítico:** versiones antiguas de Flutter fallarán en `flutter pub get` |
| **Android Studio** | Reciente (con JDK 17+ / JBR incluido) | Necesario para Android SDK, emulador y compilación Gradle |
| **Android SDK** | `36.1.0` (o la versión `compileSdk` que use Flutter) | Aceptar licencias con `flutter doctor --android-licenses` |
| **Java / JDK** | **Java 17** (`JavaVersion.VERSION_17`) | Usado por Gradle/Kotlin (`android/app/build.gradle.kts`) |
| **Gradle Wrapper** | `9.1.0` | Descargado automáticamente por `./gradlew` |
| **Android Gradle Plugin** | `9.0.1` | Definido en `android/settings.gradle.kts` |
| **Kotlin** | `2.3.20` | Definido en `android/settings.gradle.kts` |
| **Git** | Cualquier versión reciente | Para clonar y sincronizar la rama `main` |

---

## 2. Paso a Paso para Levantar el Proyecto en una PC Nueva

### Paso 1: Clonar el repositorio
```powershell
git clone https://github.com/Michaelcrispin/continental_proyecto_grado.git
cd continental_proyecto_grado
git checkout main
```

### Paso 2: Verificar Flutter y licencias Android
```powershell
flutter --version
flutter doctor
```
- Si `flutter --version` muestra Dart menor a `3.12.2`, actualizar Flutter:
  ```powershell
  flutter channel stable
  flutter upgrade
  ```
- Si `flutter doctor` reporta licencias pendientes de Android:
  ```powershell
  flutter doctor --android-licenses
  ```
  *(Aceptar todo con `y`)*.

### Paso 3: Instalar paquetes Dart/Flutter
```powershell
flutter pub get
```
> Esto también genera automáticamente `android/local.properties` con la ruta del SDK de Flutter y Android de la nueva PC.

### Paso 4: Verificar que el código compila y pasa pruebas (antes de abrir emulador)
```powershell
flutter analyze lib
flutter test
```
**Resultado esperado:**
- `flutter analyze lib` → `No issues found!`
- `flutter test` → `All tests passed!` (40 pruebas unitarias y de widgets).

### Paso 5: Preparar el dispositivo Android (Emulador o Celular)

**Opción A — Emulador Android (recomendado para pruebas rápidas):**
```powershell
flutter emulators
flutter emulators --launch <ID_DEL_EMULADOR>
```
*(Si no existe ningún emulador, crear uno desde Android Studio → **Device Manager** → Pixel con Android API 34/35/36 y Google Play / Google APIs).*

**Opción B — Celular físico Android:**
1. Activar **Opciones de desarrollador** y **Depuración por USB** en el celular.
2. Conectar por cable USB y aceptar el mensaje *"Permitir depuración USB"*.

Verificar que Flutter detecte el dispositivo:
```powershell
flutter devices
```

### Paso 6: Configurar zona horaria y GPS en el emulador (Opcional pero recomendado)
La app aplica reglas de horario boliviano (**07:30–08:00 AM** asistencia, **>= 21:00** vueltas de castigo) y geocercas en El Alto, Bolivia:

```powershell
# Fijar zona horaria de Bolivia en el emulador
adb shell setprop persist.sys.timezone "America/La_Paz"

# Fijar ubicación GPS simulada en Parada A (Cruce Villadela, El Alto)
adb emu geo fix -68.1879 -16.5174
```
> **Nota:** En `adb emu geo fix`, el orden es **`<longitud> <latitud>`**.  
> - **Parada A (Cruce Villadela):** `lat = -16.5174`, `lon = -68.1879`  
> - **Parada B (Teleférico Amarillo):** `lat = -16.5050`, `lon = -68.1635`

### Paso 7: Ejecutar la aplicación
```powershell
flutter run
```
- Para recarga rápida de UI: presionar **`r`** (Hot Reload).
- Para reiniciar estado completo: presionar **`R`** (Hot Restart).
- Si hay más de un dispositivo conectado:
  ```powershell
  flutter run -d <DEVICE_ID>
  ```

### Paso 8: Compilar APK instalable (solo cuando se necesite entregar/instalar)
```powershell
flutter build apk --release
```
El APK queda en: `build/app/outputs/flutter-apk/app-release.apk`.  
*(Nota: `*.apk` está en `.gitignore` para no subir archivos binarios pesados a GitHub).*

---

## 3. Troubleshooting Rápido (Soluciones a Errores Comunes en PC Nueva)

| Problema / Error | Causa | Solución inmediata |
| :--- | :--- | :--- |
| **`OutOfMemoryError` / Gradle daemon died** | `android/gradle.properties` tiene `-Xmx8G` y la PC nueva tiene 8 GB de RAM o menos. | Editar `android/gradle.properties` y cambiar `-Xmx8G -XX:MaxMetaspaceSize=4G` por `-Xmx3G -XX:MaxMetaspaceSize=1G`. |
| **`flutter.sdk not set in local.properties`** | `local.properties` no se sube a Git (es específico de cada PC). | Ejecutar `flutter pub get` (lo crea solo). Si falla, crear `android/local.properties` con `sdk.dir=...` y `flutter.sdk=...`. |
| **`Because continental depends on ... SDK version ^3.12.2`** | Flutter instalado en la nueva PC es antiguo. | Ejecutar `flutter channel stable && flutter upgrade`. |
| **`Unsupported class file major version` / falta Java 17** | Variable `JAVA_HOME` apunta a un JDK antiguo o inexistente. | Apuntar Flutter al JDK embebido de Android Studio: `flutter config --jdk-dir="C:\Program Files\Android\Android Studio\jbr"`. |
| **Error de `sqflite` / `databaseFactory not initialized`** | Se intentó ejecutar en `-d windows` o `-d chrome`. | Ejecutar siempre en un dispositivo o emulador **Android** (`flutter run -d emulator-5554`). |
| **Primer `flutter run` tarda mucho (3–8 min)** | Gradle 9.1.0 + AGP 9.0.1 + dependencias Maven se descargan la primera vez. | Esperar a que termine la primera compilación; las siguientes tardarán segundos. |
| **Error extraño de caché Gradle/Kotlin** | Caché corrupta o cambio de JDK. | Ejecutar `flutter clean && flutter pub get && flutter run`. |
| **Sin internet / Supabase no responde** | Firewall o falta de red. | La app es **Offline-First**: SQLite local sigue funcionando completamente y sincronizará apenas vuelva la conexión. |

---

## 4. Credenciales de Prueba Rápidas

Para probar inmediatamente después de abrir la app (lista completa en `CREDENCIALES_CONDUCTORES.md`):

| Rol | Correo / Usuario | Contraseña | Qué permite probar |
| :--- | :--- | :--- | :--- |
| **Superadmin** | `superadmin@continental.com` | `super123` | Acceso total a todos los módulos, usuarios, GPS en vivo, sanciones y cuotas |
| **Secretario de Hacienda** | `hacienda@continental.com` | `Pass1234*` | Control económico completo (Cuotas, Canastón, Pasanaku, Dashboards, PDFs) |
| **Supervisor** | `marcos.supervisor@email.com` (o CI `7192834`) | `Pass1234*` | Asistencias, vueltas, sanciones y monitoreo GPS |
| **Conductor** | `juan.quispe@email.com` (o CI `6849201`) | `Pass1234*` | Vista de conductor, marcado GPS, historial propio y cuotas propias |

---

## 5. Mapa Rápido del Código (Para Orientación Inmediata de la IA)

```text
lib/
├── main.dart                          # Punto de entrada, inicia SupabaseSyncService y SplashScreen
├── core/
│   ├── app_theme.dart                 # Tema corporativo verde sindical (#02634C)
│   ├── permisos.dart                  # RBAC por rol (superadmin, inspector, admin, supervisor, tesorero, conductor)
│   ├── filtro_gps_kalman.dart         # Filtro Kalman + anti-teletransporte + map matching + detección desvío
│   ├── documentos_alerta.dart         # Estado de vencimiento de Licencia y SOAT
│   └── validador_password.dart        # Validación de contraseñas seguras
├── domain/
│   ├── reglas_asistencia.dart         # Reglas: 07:30+30min=08:00, 2 vueltas castigo, >=21:00, Haversine, EstadoGeocerca
│   └── ruta_continental.dart          # Polilínea oficial fija Villadela <-> Teleférico Amarillo (~14.72 km)
├── services/
│   ├── database_helper.dart           # SQLite local (19 tablas + triggers sync + SHA-256 + baja lógica con bloqueo)
│   ├── supabase_sync_service.dart     # Sync bidireccional offline-first (HTTP REST PostgREST + Realtime WebSocket)
│   ├── asistencia_repo.dart           # Repositorio de asistencias y marcaciones GPS
│   ├── economia_repo.dart             # Repositorio de cuotas, pagos Efectivo/QR, dashboards, reuniones y Pasanaku
│   ├── ubicacion_vivo_service.dart    # Tracking GPS en vivo, registro de vueltas y consulta batch de flota online
│   ├── traza_vuelta_service.dart      # Trazado GPS compacto por vuelta de castigo (local + Supabase)
│   ├── recibo_pdf_service.dart        # Generador de PDFs (Recibo, Informe Económico, Informe Cuotas/Canastón)
│   ├── notificaciones_cuotas_service.dart # Notificaciones de cuotas, reuniones y Pasanaku
│   ├── recuperacion_password_service.dart # Solicitudes y aprobación de recuperación de contraseña
│   └── seed_data.dart                 # Semillas iniciales de conductores, rutas y datos base
├── screens/
│   ├── home_screen.dart               # Menú principal dinámico según rol
│   ├── asistencia/                    # Control de asistencias y marcación GPS
│   ├── conductores/                   # Lista (inicia en Activos, inactivos en gris), ficha, formulario y baja lógica
│   ├── cuotas/                        # Cuotas, cobros Efectivo/QR, Dashboards (global + individual), WhatsApp y PDFs
│   ├── gps/                           # Monitoreo GPS en Vivo (flota online animada sin lag) y Ruta Oficial
│   ├── pasanaco_screen.dart           # Pasanaku completo (sorteo ruleta/fichas/random/manual, actas y rondas)
│   ├── sanciones_screen.dart          # Sanciones, vueltas cumplidas en mapa GPS e informe WhatsApp
│   ├── vueltas_screen.dart            # Panel de vueltas de castigo
│   ├── informes_screen.dart           # Informes consolidados diarios
│   ├── reuniones_screen.dart          # Reuniones y multas por inasistencia
│   └── usuarios_screen.dart / panel_tecnico_screen.dart # Gestión de cuentas y roles
└── widgets/                           # Componentes reutilizables (vuelta_castigo_sheet, ubicacion_azul, etc.)
```

### Canales Nativos Android (`android/app/src/main/kotlin/com/example/continental/MainActivity.kt`)
- `continental/whatsapp`: abre WhatsApp directamente con mensaje pre-cargado.
- `continental/notificaciones`: muestra notificaciones locales de alta prioridad en Android.
- `continental/segundo_plano`: solicita permisos de notificaciones, ignorar optimización de batería y ubicación en segundo plano.

---

## 6. Reglas de Negocio Clave que la IA NO Debe Romper

1. **Ruta fija:** Los puntos de control **Cruce Villadela (Parada A)** y **Teleférico Amarillo (Parada B)** son fijos en código (`ruta_continental.dart`). **No** volver a agregar pantallas de calibración manual de paradas.
2. **Baja lógica obligatoria:** Al pulsar **"Eliminar conductor"** (al final de la ficha), **nunca** ejecutar `DELETE` físico. Solo cambia `estado = 'inactivo'`, bloquea la baja si tiene cuotas/sanciones/Pasanakus pendientes, lo muestra en **gris** y lo excluye del filtro **Activos**.
3. **Regla de sanciones:** Entrada `07:30 AM` con tolerancia hasta `08:00 AM`. Tardanza genera **2 vueltas de castigo** que solo cuentan como sanción a partir de las **`21:00` (9:00 PM)**.
4. **PDFs limpios:** Ninguno de los 3 PDFs (`recibo_pdf_service.dart`) debe incluir bloques de firmas al final.
5. **Verificación obligatoria tras cualquier cambio:** Ejecutar siempre `flutter analyze lib` (0 errores) y `flutter test` (todos en verde) antes de entregar cambios o hacer push.
