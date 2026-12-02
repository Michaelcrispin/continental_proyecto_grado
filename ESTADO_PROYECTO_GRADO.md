# 📊 Estado del Proyecto de Grado — Continental Trufi 101–127

**Postulante:** Michael Crispin Mamani  
**Documento revisado:** *Aplicación Móvil para el Control de Asistencia y el Cumplimiento de las Sanciones* (INCOS El Alto, 2026 — 113 págs.)  
**Código auditado:** `d:\PROYECTO_GRADO\continental` (Flutter + Dart + SQLite + Supabase)  
**Fecha de revisión:** 2026-12-02

---

## 🎯 Resumen Ejecutivo

| Área | Avance estimado | Diagnóstico |
| :--- | :---: | :--- |
| **Aplicación móvil (Flutter)** | **~95%** | Casi todo está completo, funcional y probado; incluso incluye extras valiosos que superan lo prometido en el documento. |
| **Documento de Proyecto de Grado** | **~90%** | Muy completo y bien estructurado, pero tiene **desfases puntuales entre lo que dice el texto y lo que hace la app actual** que un tribunal podría observar. |

---

## ✅ 1. Lo que YA está completo en la App (por Módulo / HU)

### 🔐 HU01 / RF01 — Usuarios, Roles y Seguridad
- [x] Inicio de sesión unificado con **CI o correo electrónico** y contraseña cifrada (**SHA-256**).
- [x] Control de acceso basado en roles (**RBAC**) en `lib/core/permisos.dart`: `superadmin`, `inspector`, `admin`, `supervisor`, `tesorero` (Secretario de Hacienda) y `conductor`.
- [x] Creación, edición, cambio de rol y desactivación lógica de cuentas de usuario (`usuarios_screen.dart` / `panel_tecnico_screen.dart`).
- [x] Cuentas inactivas bloqueadas al iniciar sesión.
- [x] **Plus implementado:** Recuperación de contraseña con flujo guiado (`recuperacion_password_service.dart`).

### 👤 HU02 / RF02 — Registro Centralizado de Conductores
- [x] Registro, edición y ficha técnica completa con datos personales, foto de perfil y documentos (CI con extensión, licencia con vencimiento, RUAT, SOAT con vencimiento y datos del automóvil).
- [x] Validación de CI único (no permite duplicados) y alertas visuales de documentos vencidos o por vencer.
- [x] Baja lógica ("Eliminar conductor" al final de la ficha): nunca borra historial, valida que no tenga cuotas/sanciones/Pasanakus pendientes, pasa al conductor a estado **Inactivo (en gris)** y lo oculta de la lista de **Activos**.
- [x] Vista en lista y cuadrícula + buscador por nombre, CI o placa + filtros (`Activos`, `Todos`, `Alertas`, `Inactivos`).

### 📍 HU03 / RF03 — Control de Asistencia mediante GPS
- [x] Captura de ubicación GPS real con `geolocator` + filtro Kalman (`filtro_gps_kalman.dart`) + histéresis de 3 lecturas consecutivas (`EstadoGeocerca`).
- [x] Validación de distancia mediante fórmula **Haversine** en los puntos de control **Cruce Villadela (Parada A)** y **Teleférico Amarillo (Parada B)**.
- [x] Registro local inmediato en **SQLite** (funciona **sin internet**) con sincronización automática hacia **Supabase (PostgreSQL)** al recuperar señal.
- [x] Vista de **Control de Asistencias** con contadores en tiempo real (`Conductores`, `A tiempo`, `Tardanzas`, `Sin marcar`), filtro por fecha y detalle de marcaciones.

### 🔄 HU04 / RF04 — Control de Vueltas mediante GPS
- [x] Registro automático del circuito completo **A → B → A** (Villadela → Teleférico Amarillo → Villadela) con hora de salida, paso por B y retorno.
- [x] Identificación de vueltas normales y vueltas de sanción (`tipo = 'sancion'`), con validación de horario nocturno (`>= 21:00`).
- [x] **Plus implementado:** Trazado GPS guardado por vuelta (`traza_vuelta_service.dart`) y visualización en mapa satelital (Esri Hybrid) con ruta oficial y trazado real del conductor.
- [x] **Plus implementado:** **Monitoreo GPS en Vivo** de toda la flota en línea en tiempo real con movimiento suave optimizado para celulares de gama baja (`gps_en_vivo_screen.dart`).

### ⚖️ HU05 / RF05 — Control de Sanciones
- [x] Detección automática de tardanzas al registrar asistencia y generación automática de la sanción vinculada.
- [x] Seguimiento de vueltas de castigo cumplidas (`X/Y`), bloqueo de cierre mientras estén incompletas y cierre automático al completar las vueltas en horario permitido.
- [x] Registro manual de respaldo por el encargado + vista de **vueltas cumplidas en mapa GPS**.
- [x] Generación y envío rápido de informe resumido de atrasados y ausentes por WhatsApp.

### 💰 HU06 / RF06 — Control Económico (Cuotas y Pasanaku)
- [x] Gestión completa de **Apoyo Económico**, **Canastón** (cronograma semanal/mensual), **Multas**, **Faltas a Reuniones** (con toma de asistencia a reuniones) y **Pasanaku** (con sorteo por ruleta/fichas/aleatorio/manual, acta y control de rondas).
- [x] Registro de cobros en **Efectivo** y **Pago con QR**, pagos parciales, saldo restante y numeración correlativa de recibos (`REC-YYYY-NNNNNN`).
- [x] **Dashboard de Cuotas** global (con filtros `Todo`, `Hoy`, `Mes`, `Año`, desglose Efectivo vs QR, cartera y top deudores) y **Dashboard individual por cuota**.
- [x] Generación de **PDFs limpios** (Recibo de pago, Informe Económico General, Informe de Cuotas/Canastón) + **Informe Semanal WhatsApp**.
- [x] **Plus implementado:** Notificaciones internas de nuevas cuotas, recordatorios y turnos de Pasanaku.

### 📑 HU07 / RF07 — Reportes e Informes
- [x] Pantalla de informes diarios consolidados (`informes_screen.dart`) con asistencia, vueltas, tardanzas y estado de sanciones.
- [x] Informes económicos con filtro por rango de fechas y exportación a PDF (`informe_economico_screen.dart`).
- [x] Historial de asistencias consultable por fecha en `asistencia_screen.dart`.

### ☁️ Arquitectura Offline-First y Sincronización
- [x] Base de datos local **SQLite** con UUIDs generados en el dispositivo + columna `sincronizado` (`0`/`1`).
- [x] Sincronización bidireccional (Push/Pull) con **Supabase (PostgreSQL)** + manejo de eliminaciones y resolución por timestamp.
- [x] 22 pruebas unitarias automatizadas pasando (`flutter test`).

---

## 🛠️ 2. Lo que FALTA o conviene completar en la App (muy poco)

1. **Selector de fecha histórica en `InformesScreen` (Prioridad ALTA — 5 min)**
   - **Por qué:** Tu **HU07 / RF07 / T14 / PA07** prometen *"consultar por fecha los informes de días anteriores"*.
   - **Estado actual:** `lib/screens/informes_screen.dart` hoy solo llama a `resumenInformesHoy()` (solo muestra el día de hoy).
   - **Solución:** Agregar un botón selector de fecha (como el de `AsistenciaScreen`) para ver el informe completo de asistencia, vueltas y sanciones de **cualquier fecha anterior**.

2. **Alerta de desvío visible para el Supervisor (Prioridad MEDIA — opcional o ajustar en doc)**
   - **Por qué:** La sección `3.2.4.3` (pág. 69), Tabla 61 (pág. 80), Tabla 62 (pág. 81) y Cap. IV (pág. 90) dicen que *"se registra el desvío en la vuelta y se genera una alerta para el supervisor"*.
   - **Estado actual:** La app ya calcula `fueraDeRuta` (`> 20 m`) en `filtro_gps_kalman.dart` y avisa en pantalla al conductor, pero **no persiste el desvío en BD ni muestra una notificación/badge de desvío al supervisor** en `GpsEnVivoScreen`.
   - **Solución:** O bien enviar la bandera `fuera_de_ruta` dentro de la ubicación en vivo para mostrar un badge rojo `"Desvío"` en el mapa del supervisor (sencillo), o bien acotar en el documento que la alerta de desvío se muestra en el mapa de seguimiento de ruta.

3. **Compilar el APK final de entrega (al terminar todo)**
   - Cuando confirmes que ya no harás más cambios, generar el `app-continental.apk` limpio y probarlo en celular físico Android (y verificar `flutter analyze` + `flutter test`).

---

## ⚠️ 3. Contradicciones entre el DOCUMENTO y la APP (¡Corregir antes de defender!)

Estos puntos son **súper importantes**: son exactamente las cosas en las que un tribunal suele hacer preguntas incómodas si nota que el PDF dice una cosa y la app muestra otra.

| # | Qué dice el Documento | Qué hace realmente la App | Qué debes hacer |
| :-: | :--- | :--- | :--- |
| **1** | **Hora límite `7:30 a.m.` y `3 vueltas`** en Cap. I (p. 13), RF05 (p. 46), HU05 (p. 50), T9–T10 (p. 64), CRC (p. 67), PA05 (p. 73), Reunión 4 (p. 78) y Cap. IV (p. 91). *(Pero tus propias Fig. 14 p. 59 y Fig. 22 p. 76 dicen `08:00 AM` y `2 vueltas`!)* | Entrada `07:30 AM` con 30 min de tolerancia (límite **`08:00 AM`**) y **`2 vueltas`** de castigo (desde las **`21:00 / 9:00 PM`**). | **Unificar todo el documento** a: *"hora de entrada 07:30 a.m. con tolerancia hasta las 08:00 a.m., sancionando con 2 vueltas adicionales a partir de las 9:00 p.m."* Así coincide con la app y con tus Figuras 14, 20 y 22. |
| **2** | **Pantalla para configurar Puntos A y B y radio** en RNF02 (p. 47), sección `3.2.4.4` (p. 69), Tabla 61 (p. 80) y Cap. IV (p. 91). | **Se eliminó** `PuntosControlScreen` porque la ruta es fija y evitar que alguien altere las coordenadas por error. | **Actualizar el documento:** eliminar `3.2.4.4` (o replantearla como *"Puntos de control georreferenciados fijos de la ruta oficial"*) y ajustar RNF02, Tabla 61 y Cap. IV. |
| **3** | **"Zona rectangular (lat/lon mín y máx)"** en `3.2.4.3` (p. 69) y Cap. IV (p. 90). | Usa **geocerca circular (`latitud`, `longitud`, `radio_m`)** con fórmula **Haversine** (igual que tu Tabla 7, Fig. 13, RF03, HU03 y T5). | Cambiar *"zona rectangular"* por **"geocerca circular (coordenadas centrales + radio de tolerancia en metros con fórmula Haversine)"** en `3.2.4.3` y Cap. IV. |
| **4** | **`hash con salt, como se explica en la sección 2.2.6.2`** en `3.2.4.2` (p. 68). | En el documento **no existe sección 2.2.6.2** (solo `2.2.6`), y la app usa **cifrado SHA-256** (tal como dice tu Fig. 13 p. 58). | Corregir `3.2.4.2` a **"cifrada mediante algoritmo hash SHA-256 (sección 2.2.6)"**. |
| **5** | **Paquete `supabase_flutter`** en págs. 21, 22 y 68. | En `pubspec.yaml` la app usa **HTTP REST directo contra la API PostgREST de Supabase** (más liviano y sin dependencias pesadas). | Cambiar `supabase_flutter` por **"API REST de Supabase (PostgREST) mediante solicitudes HTTP seguras"** en págs. 21, 22 y 68. |
| **6** | **Cantidad de tablas:** Tabla 7 (p. 39) y Tabla 64 (p. 82) listan **10 tablas**, mientras que `3.2.1.2` (págs. 56–60) muestra **15 tablas**. | SQLite tiene esas 15 tablas + `conductor_automovil`, `horario`, `bitacora`, `configuracion` (y 2 tablas internas de sincronización). | Aclarar en Tabla 7 y Tabla 64 que las 10 tablas son las **principales evaluadas en Puntos de Función** o actualizar la Tabla 7 para coincidir con las 15 del ER (`3.2.1.2`). |
| **7** | **Cruce de 2 puntos para asistencia diaria** en RF03 / HU03 / PA03. | La asistencia matutina se registra en el punto de control (Parada A / B) y las **vueltas** validan el recorrido completo A → B → A. | Tenerlo claro al explicar en defensa: asistencia valida la llegada en punto de control (07:30–08:00), y el módulo de vueltas valida el cruce completo A → B → A. |

---

## 📝 4. Detalles de Forma y Presentación a Pulir en el Documento

- **Capturas de pantalla desactualizadas (págs. 75–76):**
  - **Fig. 18 (Lista de conductores):** ahora abre en `Activos` (y muestra inactivos en gris).
  - **Fig. 22 (Sanciones):** ahora muestra `Pendientes`, `En curso`, `Cumplidas` y botón de mapa GPS por vuelta.
  - **Fig. 24 (Dashboard de Cuotas):** todavía muestra el chip `+9999.9%` que ya quitamos hoy; reemplázala por la captura actual (en `Todo`, con Efectivo + QR reales y sin ese porcentaje).
  - **Agregar 1 o 2 capturas** del **Monitoreo GPS en Vivo** (flota en línea) y del **Pasanaku / Informe PDF**, porque suman muchísimos puntos ante el tribunal.
- **Figuras 13, 14 y 15 (Tablas de BD, págs. 58–60):**
  - Corregir errores de texto en las imágenes:
    - `"Cruce, Vialdea"` → `Cruce Villadela`
    - `"sive para iniciar sesión"` → `sirve para iniciar sesión`
    - `"basanaco"` / `"pissanaco"` / `"Pisanicla"` → `pasanaco` / `Pasanaku`
    - Varias claves primarias (`id_sancion`, `id_tipo_cuota`, `id_pasanaco`, `id_ronda`, `id_participante`, `id_cuota`) aparecen marcadas como **`FK`** en vez de **`PK`**.
- **Figura 10 (Tablero Kanban, pág. 53):**
  - Muestra la mayoría de tarjetas aún en *A medias / Siguiente / Pendiente*. Conviene actualizar la captura mostrando el tablero al cierre del proyecto (casi todo en **HECHO**).
- **Redacción / Typo menores:**
  - **Pág. 3 (`1.1.2`):** faltan dos puntos `:` después de cada cargo (ej. *Secretario de Hacienda: Se encarga...*).
  - **Págs. 7 y 8 (Tablas 4 y 5, fila `DIFERENCIAS`):** las frases empiezan cortadas en minúscula (`"integra control..."` y `"exclusivamente en el control..."`). Completarlas (ej. *"No integra control de asistencia..."* y *"El presente proyecto se enfoca exclusivamente..."*).
  - **Anexos:** Ya tienes **Anexo A (Árbol de Problemas)** y **Anexo B (Árbol de Objetivos)**. Si tu tutora lo solicita, agrega **Anexo C (Guía de entrevista y cuestionario aplicado)** y **Anexo D (Manual de usuario breve)**.

---

## 🚀 5. Plan Rápido Recomendado para Dejarlo al 100%

1. **En la app (10–15 min):**
   - [ ] Agregar selector de fecha en `InformesScreen` (para consultar informes de días anteriores y cumplir HU07 / PA07 al 100%).
   - [ ] *(Opcional)* Mostrar indicador de desvío de ruta en `GpsEnVivoScreen` si un conductor activo se sale `> 20 m` de la ruta oficial.
   - [ ] Ejecutar `flutter analyze` y `flutter test`, luego generar el APK final.
2. **En el documento Word/PDF:**
   - [ ] Unificar regla de sanción (`08:00 a.m.` y `2 vueltas desde 21:00`) en todo el documento.
   - [ ] Corregir `3.2.4.3` (geocerca circular Haversine), `3.2.4.4` (puntos fijos), `3.2.4.2` (SHA-256 sin referencia rota a 2.2.6.2) y `supabase_flutter` → API REST Supabase.
   - [ ] Reemplazar capturas de **Fig. 10**, **Fig. 13–15** (corrigiendo `PK` y typos), **Fig. 18**, **Fig. 22** y **Fig. 24**.
   - [ ] Corregir typos menores en pág. 3 y págs. 7–8.
