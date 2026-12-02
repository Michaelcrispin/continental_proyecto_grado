# DOCUMENTACIÓN TÉCNICA PARA IA Y DESARROLLADORES: INTEGRACIÓN HÍBRIDA SQLITE + SUPABASE
**Proyecto:** Sistema Móvil de Control de Asistencia GPS, Sanciones, Vueltas y Gestión Económica — *Sindicato Mixto de Transporte Radio Taxi Continental (Grupos 101-127)*  
**Framework:** Flutter (Dart SDK `^3.12.2`)  
**Arquitectura de Datos:** Híbrida **Offline-First** (`sqflite` SQLite local + `Supabase` PostgreSQL en la nube con PostgREST y Realtime WebSockets).

---

## 1. CREDENCIALES Y ENDPOINTS DE SUPABASE CONFIGURADOS

La aplicación se conecta directamente al proyecto de producción en Supabase:

- **Project URL:** `https://pzzrjhkfltbbjqbaztrt.supabase.co`
- **Publishable / Anon Key:** `sb_publishable_GsSPmT7q_z6-P0NHdesYnA_uMl_NbVR`
- **Endpoint REST (PostgREST):** `https://pzzrjhkfltbbjqbaztrt.supabase.co/rest/v1/<table>`
- **Endpoint Realtime (Phoenix WebSocket):** `wss://pzzrjhkfltbbjqbaztrt.supabase.co/realtime/v1/websocket?apikey=sb_publishable_GsSPmT7q_z6-P0NHdesYnA_uMl_NbVR&vsn=1.0.0`

> **Nota para otras IAs:** No se utiliza el paquete externo `supabase_flutter` para evitar conflictos de compilación con Gradle/Android SDK. Toda la comunicación HTTP (`GET`, `POST` Upsert con `Prefer: resolution=merge-duplicates,return=minimal`, `DELETE`) y WebSocket (`postgres_changes` en el canal `realtime:public`) está implementada de forma nativa usando `dart:io` (`HttpClient` y `WebSocket`) dentro de `lib/services/supabase_sync_service.dart`.

---

## 2. ARCHIVOS NUEVOS Y MODIFICADOS PARA LA CONEXIÓN CON SUPABASE

### 2.1. Archivos Nuevos Creados
1. **`d:\PROYECTO_GRADO\supabase_schema.sql`**:
   - Script DDL en PostgreSQL ejecutado en el **SQL Editor** de Supabase.
   - Define las **19 tablas** en el esquema `public` (las 15 tablas del modelo relacional principal más las 4 tablas operativas/auxiliares `conductor_automovil`, `horario`, `bitacora`, `configuracion`).
   - Desactiva `ROW LEVEL SECURITY` (`ALTER TABLE ... DISABLE ROW LEVEL SECURITY`) para permitir sincronización directa entre los dispositivos del sindicato.
   - Agrega las tablas a la publicación `supabase_realtime` (`ALTER PUBLICATION supabase_realtime ADD TABLE ...`) para emitir eventos en vivo por WebSocket.

2. **`d:\PROYECTO_GRADO\continental\lib\services\supabase_sync_service.dart`**:
   - Servicio Singleton (`SupabaseSyncService.instance`) encargado de toda la sincronización bidireccional entre el SQLite local (`continental.db`) y Supabase PostgreSQL.

### 2.2. Archivos Modificados para Integrar la Sincronización
1. **`d:\PROYECTO_GRADO\continental\lib\main.dart`**:
   - Llama a `SupabaseSyncService.instance.inicializar()` en `main()` justo después de `WidgetsFlutterBinding.ensureInitialized()`.
2. **`d:\PROYECTO_GRADO\continental\lib\screens\splash_screen.dart`**:
   - Ejecuta `SupabaseSyncService.instance.sincronizarAhora(forzarPull: true)` en paralelo con la pantalla de carga inicial (con timeout de 4 segundos para no bloquear el arranque si no hay internet).
3. **`d:\PROYECTO_GRADO\continental\lib\services\database_helper.dart`**:
   - Instala los triggers SQLite de captura automática (`SupabaseSyncService.instance.instalarTriggersSQLite(db)`) al final de `onOpen`.
   - Usa UUIDs determinísticos (`_seedUuid(String key)`) y timestamp semilla fijo (`kSupabaseSeedTimestamp = '2026-11-01T00:00:00.000'`) para que ningún celular recién instalado sobrescriba datos reales de la nube.
   - Llama a `SupabaseSyncService.instance.sincronizarAhora(forzarPull: true)` dentro de `login()` antes de validar credenciales, permitiendo que usuarios creados en un dispositivo inicien sesión inmediatamente en otro dispositivo.
   - Dispara `SupabaseSyncService.instance.notificarCambioLocal()` en `insertar()`, `actualizar()` y `eliminar()`.
4. **Pantallas Suscritas a Cambios en Tiempo Real (`cambiosRemotosNotifier`)**:
   - Todas las pantallas principales escuchan `SupabaseSyncService.instance.cambiosRemotosNotifier` (`ValueNotifier<int>`) en `initState()` y se desuscriben en `dispose()` para recargar sus datos automáticamente cuando llega un cambio desde otro dispositivo:
     - `lib/screens/home_screen.dart`
     - `lib/screens/asistencia/asistencia_screen.dart`
     - `lib/screens/sanciones_screen.dart`
     - `lib/screens/vueltas_screen.dart`
     - `lib/screens/cuotas/cuotas_screen.dart`
     - `lib/screens/cuotas/cuota_detalle_screen.dart`
     - `lib/screens/cuotas/cuota_conductor_detalle_screen.dart`
     - `lib/screens/pasanaco_screen.dart` (tanto `PasanacoScreen` como `PasanacoDetalleScreen`)
     - `lib/screens/reuniones_screen.dart`
     - `lib/screens/conductores/conductores_screen.dart`

---

## 3. CÓMO FUNCIONA EL MOTOR DE SINCRONIZACIÓN (`SupabaseSyncService`)

### 3.1. Orden Jerárquico de Tablas (Respeto Estricto de Foreign Keys)
Para evitar errores de llave foránea (`FOREIGN KEY constraint failed`) tanto en SQLite como en PostgreSQL, las 19 tablas se sincronizan siempre en orden **Padre ➔ Hijo**:

| Orden | Tabla | Llave Primaria (`on_conflict`) | Descripción |
| :---: | :--- | :--- | :--- |
| 1 | `usuario` | `id_usuario` | Cuentas de acceso (`superadmin`, `admin`, `tesorero`, `supervisor`, `conductor`) |
| 2 | `conductor` | `id_conductor` | Ficha del afiliado (vinculado `1:1` con `usuario`) |
| 3 | `automovil` | `id_auto` | Vehículo del conductor (`placa`, `ruat`, `soat`) |
| 4 | `conductor_automovil` | `id_conductor,id_auto` | Relación conductor-vehículo |
| 5 | `punto_de_control` | `id_punto` | Geocercas GPS (Parada A: Cruce Villadela, Parada B: Teleférico Amarillo) |
| 6 | `horario` | `id_horario` | Horario de control y tolerancia (`horario_manana`) |
| 7 | `asistencia` | `id_asistencia` | Marcaciones de asistencia GPS/manual en Parada A |
| 8 | `sancion` | `id_sancion` | Sanciones por atraso (vueltas asignadas vs cumplidas) |
| 9 | `vueltas` | `id_vuelta` | Registro individual de vueltas de castigo completadas por GPS |
| 10 | `tipo_cuota` | `id_tipo_cuota` | Conceptos/campañas de cobro (`ayuda`, `canaston`, `pasanaco`, `multa`) |
| 11 | `reunion` | `id_reunion` | Asambleas/reuniones convocadas |
| 12 | `asistencia_reunion` | `id_asistencia_reunion` | Control de lista por conductor en cada reunión |
| 13 | `pasanaco` | `id_pasanaco` | Juegos de Pasanaku y configuración de sorteo |
| 14 | `participante_pasanaco` | `id_participante` | Conductores participantes y su `numero_turno` |
| 15 | `ronda_pasanaco` | `id_ronda` | Cronograma de entregas por turno/ronda del Pasanaku |
| 16 | `cuota` | `id_cuota` | Obligación individual de pago por conductor |
| 17 | `pago` | `id_pago` | Recibos de cobro emitidos (`nro_recibo` único) |
| 18 | `configuracion` | `clave` | Parámetros globales del sistema |
| 19 | `bitacora` | `id_bitacora` | Historial de auditoría |

### 3.2. Captura Automática en SQLite mediante Triggers (`instalarTriggersSQLite`)
Muchos repositorios (`DatabaseHelper`, `AsistenciaRepo`, `EconomiaRepo`) escriben directamente con `db.insert`, `db.update`, `db.delete` o `txn.update`/`txn.delete`. Para no depender de llamadas manuales en cada método:

1. **Tabla `_sync_control (id, aplicando_remoto)`**:
   - Bandera interna (`0` o `1`). Cuando `SupabaseSyncService` está aplicando cambios descargados de Supabase, pone `aplicando_remoto = 1` para que los triggers locales no se disparen en bucle.
2. **Tabla `_sync_eliminados (id_cola, tabla, pk_col, pk_val, pk_col2, pk_val2, created_at)`**:
   - Cada tabla tiene un trigger `AFTER DELETE` (`trg_sync_del_<tabla>`).
   - Cuando el usuario elimina cualquier registro localmente (ej. borrar una cuota, un pasanaku, una reunión o resetear asistencias) mientras `aplicando_remoto = 0`, el trigger guarda automáticamente la llave primaria eliminada en `_sync_eliminados`.
   - En el siguiente ciclo de sync, `_empujarEliminacionesPendientes()` envía `DELETE /rest/v1/<tabla>?<pk>=eq.<val>` a Supabase.
3. **Trigger `AFTER UPDATE` (`trg_sync_upd_<tabla>`)**:
   - Si cualquier consulta local modifica una fila que tenía `sincronizado = 1` sin haber puesto explícitamente `sincronizado = 0`, el trigger cambia automáticamente `sincronizado = 0` para que se suba a Supabase.

### 3.3. Ciclo de Sincronización (`sincronizarAhora`)
Se ejecuta al iniciar la app, al recibir un evento WebSocket de Supabase Realtime, cada 2 segundos si hay cambios locales pendientes (`sincronizado = 0` o `_sync_eliminados`), y cada 6 segundos como respaldo:

1. **Paso 1 (Push Deletes):** Envía a Supabase todos los `DELETE` acumulados en `_sync_eliminados`.
2. **Paso 2 (Pull & Reconciliación):**
   - Descarga las 19 tablas desde Supabase en paralelo.
   - Ejecuta `_reconciliarIdsNaturales()`: si un registro local y uno remoto representan la misma entidad por clave única natural (`usuario.gmail`, `conductor.ci`, `automovil.placa`, `punto_de_control.orden/nombre`, `tipo_cuota.nombre`, `reunion.tema`, `pago.nro_recibo`) pero tenían distinto UUID, migra el UUID local y todas sus llaves foráneas al UUID canónico de Supabase.
   - Inserta registros nuevos, actualiza registros modificados (comparando `updated_at` y priorizando la nube sobre semillas por defecto `kSupabaseSeedTimestamp`), y elimina localmente registros con `sincronizado = 1` que hayan sido borrados en Supabase desde otro celular.
3. **Paso 3 (Push Upserts):**
   - Toma todas las filas locales con `sincronizado = 0`, las envía a Supabase mediante `POST /rest/v1/<tabla>?on_conflict=<pk>` con `Prefer: resolution=merge-duplicates,return=minimal`, y al recibir HTTP `200/201/204` las marca localmente con `sincronizado = 1`.

---

## 4. INSTRUCCIONES PARA OTRAS IAs SI SE MODIFICA LA BASE DE DATOS EN EL FUTURO

1. **Si solo se modifican datos o lógica de pantallas:**
   - No es necesario cambiar nada en `SupabaseSyncService`. Los triggers SQLite detectan cualquier `INSERT`, `UPDATE` o `DELETE` automáticamente.
2. **Si se agrega una columna nueva a una tabla existente:**
   - Agregar la columna en `_onCreate` y en una migración `_onUpgrade` (o auto-reparación en `onOpen`) dentro de `lib/services/database_helper.dart`.
   - Ejecutar también en el **SQL Editor** de Supabase:
     ```sql
     ALTER TABLE public.<nombre_tabla> ADD COLUMN IF NOT EXISTS <nueva_columna> <TIPO>;
     ```
3. **Si se crea una tabla nueva:**
   - Incluir las columnas `created_at TEXT NOT NULL`, `updated_at TEXT NOT NULL` y `sincronizado INTEGER NOT NULL DEFAULT 0`.
   - Registrar la tabla y su llave primaria en `_tablasOrdenadas` y `_pkTabla` dentro de `lib/services/supabase_sync_service.dart` (respetando el orden Padre ➔ Hijo).
   - Crear la tabla equivalente en Supabase (`supabase_schema.sql`) con `DISABLE ROW LEVEL SECURITY` y agregarla a `supabase_realtime`.
