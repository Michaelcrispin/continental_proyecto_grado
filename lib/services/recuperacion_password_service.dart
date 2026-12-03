import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../core/normalizadores.dart';
import '../core/permisos.dart';
import '../core/validador_password.dart';
import 'database_helper.dart';
import 'notificaciones_cuotas_service.dart';
import 'sesion_service.dart';
import 'supabase_sync_service.dart';

/// Modelo de una solicitud de restablecimiento de contraseña respaldada por `bitacora`.
class SolicitudPasswordItem {
  final String idBitacora;
  final String idUsuario;
  final String nombre;
  final String rol;
  final String ci;
  final String gmail;
  final String identificadorUsado;
  final String estado; // 'pendiente' | 'aprobada' | 'rechazada' | 'completada' | 'expirada'
  final String createdAt;
  final String updatedAt;
  final String? aprobadoEn;
  final String? aprobadoPor;
  final String? expiraEn;

  const SolicitudPasswordItem({
    required this.idBitacora,
    required this.idUsuario,
    required this.nombre,
    required this.rol,
    required this.ci,
    required this.gmail,
    required this.identificadorUsado,
    required this.estado,
    required this.createdAt,
    required this.updatedAt,
    this.aprobadoEn,
    this.aprobadoPor,
    this.expiraEn,
  });

  /// Verdadero si fue aprobada por Administración y aún no venció su ventana de tiempo.
  bool estaAprobadaVigente({DateTime? ahora}) {
    if (estado != 'aprobada') return false;
    final exp = NotificacionesCuotasService.parseFechaLocal(expiraEn);
    if (exp == null) return true;
    return !(ahora ?? DateTime.now()).isAfter(exp);
  }

  /// Minutos restantes de validez tras la aprobación del administrador.
  int minutosRestantes({DateTime? ahora}) {
    final exp = NotificacionesCuotasService.parseFechaLocal(expiraEn);
    if (exp == null) return 0;
    final secs = exp.difference(ahora ?? DateTime.now()).inSeconds;
    if (secs <= 0) return 0;
    final mins = (secs / 60).ceil();
    return mins > 30 ? 30 : mins;
  }

  /// Resumen legible del identificador del solicitante (CI o correo).
  String get etiquetaIdentificador {
    if (ci.trim().isNotEmpty) return 'CI $ci';
    if (gmail.trim().isNotEmpty) return gmail;
    return identificadorUsado;
  }
}

/// Servicio para gestionar solicitudes de cambio de contraseña 100% dentro de la app
/// (sin WhatsApp ni correo externo), sincronizadas en tiempo real con Supabase
/// mediante la tabla `bitacora`.
///
/// Flujo:
/// 1. El usuario en el Login ingresa su CI o correo y envía la solicitud (`pendiente`).
/// 2. Solo `superadmin` y `admin` (Secretario General) reciben la notificación y ven la solicitud
///    en Solicitudes (se excluye explícitamente a `inspector`, `tesorero`/Hacienda, `supervisor` y `conductor`).
/// 3. El administrador aprueba (`aprobada`, válida 30 min y un solo uso) o rechaza (`rechazada`).
/// 4. En la pantalla de recuperación del usuario se habilita automáticamente el formulario
///    para ingresar su nueva contraseña; al guardar pasa a `completada`.
class RecuperacionPasswordService {
  RecuperacionPasswordService._internal();
  static final RecuperacionPasswordService instance =
      RecuperacionPasswordService._internal();

  static const String tablaUsuario = 'usuario';
  static const String accionPendiente = 'solicitud_password_pendiente';
  static const String accionAprobada = 'solicitud_password_aprobada';
  static const String accionRechazada = 'solicitud_password_rechazada';
  static const String accionCompletada = 'solicitud_password_completada';

  static const Duration duracionAprobacion = Duration(minutes: 30);
  static const String _kSolicitudActivaUsuarioId = 'recup_pass_usuario_activo';
  static const _uuid = Uuid();

  /// Guarda el `id_usuario` con solicitud activa en este dispositivo para reanudarla
  /// automáticamente si el usuario cierra y vuelve a abrir "Olvidé mi contraseña".
  Future<void> _guardarUsuarioActivo(String idUsuario) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kSolicitudActivaUsuarioId, idUsuario);
  }

  /// Limpia la solicitud activa recordada en este dispositivo.
  Future<void> limpiarSolicitudActivaGuardada() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kSolicitudActivaUsuarioId);
  }

  /// Recupera la solicitud activa guardada en este dispositivo (si existe y no fue completada).
  Future<SolicitudPasswordItem?> obtenerSolicitudActivaGuardada({
    bool sincronizar = true,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final idUsuario = prefs.getString(_kSolicitudActivaUsuarioId);
    if (idUsuario == null || idUsuario.isEmpty) return null;

    final sol = await obtenerUltimaSolicitudDeUsuario(
      idUsuario,
      sincronizar: sincronizar,
    );
    if (sol == null || sol.estado == 'completada') {
      await limpiarSolicitudActivaGuardada();
      return null;
    }
    return sol;
  }

  /// Solo los roles que gestionan usuarios (`superadmin` y `admin`/Secretario General)
  /// reciben notificaciones y pueden aprobar/rechazar solicitudes de contraseña.
  /// Se excluye explícitamente a `inspector`, `tesorero` (Secretario de Hacienda), `supervisor` y `conductor`.
  static bool puedeGestionarSolicitudes(String? rol) {
    final r = (rol ?? '').toLowerCase().trim();
    if (r == 'tesorero' || r == 'hacienda') return false;
    return Permisos.puedeEditar(r, Permisos.moduloUsuarios);
  }

  static String _estadoDesdeAccion(
    String accion, {
    String? expiraEn,
    DateTime? ahora,
  }) {
    switch (accion) {
      case accionPendiente:
        return 'pendiente';
      case accionAprobada:
        final exp = NotificacionesCuotasService.parseFechaLocal(expiraEn);
        if (exp != null && (ahora ?? DateTime.now()).isAfter(exp)) {
          return 'expirada';
        }
        return 'aprobada';
      case accionRechazada:
        return 'rechazada';
      case accionCompletada:
        return 'completada';
      default:
        return 'pendiente';
    }
  }

  static SolicitudPasswordItem? fromBitacoraRow(
    Map<String, dynamic> row, {
    DateTime? ahora,
  }) {
    final idBitacora = row['id_bitacora']?.toString() ?? '';
    final accion = row['accion']?.toString() ?? '';
    final idUsuario = row['id_registro']?.toString() ?? '';
    if (idBitacora.isEmpty || idUsuario.isEmpty) return null;

    Map<String, dynamic> meta = {};
    final detallesRaw = row['detalles']?.toString();
    if (detallesRaw != null && detallesRaw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(detallesRaw);
        if (decoded is Map<String, dynamic>) {
          meta = decoded;
        }
      } catch (_) {}
    }

    final expiraEn = meta['expira_en']?.toString();
    final estado = _estadoDesdeAccion(
      accion,
      expiraEn: expiraEn,
      ahora: ahora,
    );

    return SolicitudPasswordItem(
      idBitacora: idBitacora,
      idUsuario: idUsuario,
      nombre: meta['nombre']?.toString() ?? 'Usuario',
      rol: meta['rol']?.toString() ?? 'conductor',
      ci: meta['ci']?.toString() ?? '',
      gmail: meta['gmail']?.toString() ?? '',
      identificadorUsado: meta['identificador']?.toString() ?? '',
      estado: estado,
      createdAt: row['created_at']?.toString() ?? '',
      updatedAt: row['updated_at']?.toString() ?? '',
      aprobadoEn: meta['aprobado_en']?.toString(),
      aprobadoPor: meta['aprobado_por']?.toString(),
      expiraEn: expiraEn,
    );
  }

  /// Busca una cuenta activa por correo o CI (sincronizando primero con Supabase).
  Future<Map<String, dynamic>?> buscarCuentaActiva(
    String identificador, {
    bool sincronizar = true,
  }) async {
    final id = identificador.trim();
    if (id.isEmpty) return null;

    if (sincronizar) {
      try {
        await SupabaseSyncService.instance.sincronizarAhora(forzarPull: true);
      } catch (_) {}
    }

    final db = await DatabaseHelper.instance.database;

    if (id.contains('@')) {
      final rows = await db.rawQuery('''
        SELECT u.id_usuario, u.nombre, u.rol, u.gmail, u.estado, c.ci
        FROM usuario u
        LEFT JOIN conductor c ON c.id_usuario = u.id_usuario
        WHERE LOWER(u.gmail) = ? AND u.estado = 'activo'
        LIMIT 1
      ''', [id.toLowerCase()]);
      return rows.isEmpty ? null : rows.first;
    }

    final ciNorm = Normalizadores.normalizarCi(id);
    final rows = await db.rawQuery('''
      SELECT u.id_usuario, u.nombre, u.rol, u.gmail, u.estado, c.ci
      FROM usuario u
      JOIN conductor c ON c.id_usuario = u.id_usuario
      WHERE (c.ci = ? OR c.ci_normalizado = ?)
        AND u.estado = 'activo'
      LIMIT 1
    ''', [id, ciNorm]);
    return rows.isEmpty ? null : rows.first;
  }

  /// Devuelve la solicitud más reciente de un usuario (sincronizando opcionalmente con Supabase).
  Future<SolicitudPasswordItem?> obtenerUltimaSolicitudDeUsuario(
    String idUsuario, {
    bool sincronizar = true,
  }) async {
    if (sincronizar) {
      try {
        await SupabaseSyncService.instance.sincronizarAhora(forzarPull: true);
      } catch (_) {}
    }

    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'bitacora',
      where:
          'tabla = ? AND id_registro = ? AND accion IN (?, ?, ?, ?)',
      whereArgs: [
        tablaUsuario,
        idUsuario,
        accionPendiente,
        accionAprobada,
        accionRechazada,
        accionCompletada,
      ],
      orderBy: 'created_at DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return fromBitacoraRow(rows.first);
  }

  /// Crea una solicitud de restablecimiento de contraseña para el usuario indicado por CI o correo.
  /// Si ya existe una solicitud pendiente o aprobada vigente, devuelve esa misma sin duplicar.
  Future<SolicitudPasswordItem> crearSolicitud(String identificador) async {
    final cuenta = await buscarCuentaActiva(identificador, sincronizar: true);
    if (cuenta == null) {
      throw Exception(
        'No encontramos una cuenta activa con ese CI o correo.',
      );
    }

    final idUsuario = cuenta['id_usuario'].toString();
    final existente = await obtenerUltimaSolicitudDeUsuario(
      idUsuario,
      sincronizar: false,
    );
    if (existente != null &&
        (existente.estado == 'pendiente' ||
            existente.estaAprobadaVigente())) {
      await _guardarUsuarioActivo(idUsuario);
      return existente;
    }

    final db = await DatabaseHelper.instance.database;
    final now = DateTime.now().toIso8601String();
    final idBitacora = _uuid.v4();
    final detalles = jsonEncode({
      'nombre': cuenta['nombre']?.toString() ?? 'Usuario',
      'rol': cuenta['rol']?.toString() ?? 'conductor',
      'ci': cuenta['ci']?.toString() ?? '',
      'gmail': cuenta['gmail']?.toString() ?? '',
      'identificador': identificador.trim(),
    });

    final fila = {
      'id_bitacora': idBitacora,
      'accion': accionPendiente,
      'tabla': tablaUsuario,
      'id_registro': idUsuario,
      'id_usuario': idUsuario,
      'detalles': detalles,
      'created_at': now,
      'updated_at': now,
      'sincronizado': 0,
    };

    await db.insert('bitacora', fila);
    await _guardarUsuarioActivo(idUsuario);
    try {
      await SupabaseSyncService.instance.sincronizarAhora(forzarPull: false);
    } catch (_) {
      SupabaseSyncService.instance.notificarCambioLocal();
    }

    return fromBitacoraRow(fila)!;
  }

  /// Lista todas las solicitudes de restablecimiento de contraseña pendientes de aprobación.
  Future<List<SolicitudPasswordItem>> listarSolicitudesPendientes({
    bool sincronizar = false,
  }) async {
    if (sincronizar) {
      try {
        await SupabaseSyncService.instance.sincronizarAhora(forzarPull: true);
      } catch (_) {}
    }

    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'bitacora',
      where: 'tabla = ? AND accion = ?',
      whereArgs: [tablaUsuario, accionPendiente],
      orderBy: 'created_at DESC',
    );

    final lista = <SolicitudPasswordItem>[];
    for (final r in rows) {
      final item = fromBitacoraRow(r);
      if (item != null) lista.add(item);
    }
    return lista;
  }

  /// Lista todas las solicitudes de contraseña (pendientes e historial reciente).
  Future<List<SolicitudPasswordItem>> listarTodasLasSolicitudes({
    bool sincronizar = false,
  }) async {
    if (sincronizar) {
      try {
        await SupabaseSyncService.instance.sincronizarAhora(forzarPull: true);
      } catch (_) {}
    }

    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'bitacora',
      where: 'tabla = ? AND accion IN (?, ?, ?, ?)',
      whereArgs: [
        tablaUsuario,
        accionPendiente,
        accionAprobada,
        accionRechazada,
        accionCompletada,
      ],
      orderBy: 'created_at DESC',
      limit: 50,
    );

    final lista = <SolicitudPasswordItem>[];
    for (final r in rows) {
      final item = fromBitacoraRow(r);
      if (item != null) lista.add(item);
    }
    return lista;
  }

  /// Aprueba una solicitud pendiente (solo `superadmin` o `admin`).
  /// Habilita al usuario para cambiar su contraseña durante 30 minutos (un solo uso).
  Future<void> aprobarSolicitud(String idBitacora) async {
    if (!puedeGestionarSolicitudes(SesionService.instance.rol)) {
      throw Exception(
        'Tu rol no tiene permiso para aprobar solicitudes de contraseña.',
      );
    }

    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'bitacora',
      where: 'id_bitacora = ?',
      whereArgs: [idBitacora],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw Exception('La solicitud ya no existe.');
    }

    Map<String, dynamic> meta = {};
    final raw = rows.first['detalles']?.toString();
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final dec = jsonDecode(raw);
        if (dec is Map<String, dynamic>) meta = Map<String, dynamic>.from(dec);
      } catch (_) {}
    }

    final ahoraUtc = DateTime.now().toUtc();
    final nowIso = DateTime.now().toIso8601String();
    final aprobadoUtcIso = ahoraUtc.toIso8601String();
    final expiraUtcIso = ahoraUtc.add(duracionAprobacion).toIso8601String();
    meta['aprobado_por'] = SesionService.instance.nombre ?? 'Administración';
    meta['aprobado_por_id'] = SesionService.instance.idUsuario;
    meta['aprobado_en'] = aprobadoUtcIso;
    meta['expira_en'] = expiraUtcIso;

    await db.update(
      'bitacora',
      {
        'accion': accionAprobada,
        'detalles': jsonEncode(meta),
        'updated_at': nowIso,
        'sincronizado': 0,
      },
      where: 'id_bitacora = ?',
      whereArgs: [idBitacora],
    );

    try {
      await SupabaseSyncService.instance.sincronizarAhora(forzarPull: false);
    } catch (_) {
      SupabaseSyncService.instance.notificarCambioLocal();
    }
    await NotificacionesCuotasService.instance.evaluarNotificaciones(
      dispararPopupsNuevos: false,
    );
  }

  /// Rechaza una solicitud pendiente (solo `superadmin` o `admin`).
  Future<void> rechazarSolicitud(String idBitacora) async {
    if (!puedeGestionarSolicitudes(SesionService.instance.rol)) {
      throw Exception(
        'Tu rol no tiene permiso para rechazar solicitudes de contraseña.',
      );
    }

    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'bitacora',
      where: 'id_bitacora = ?',
      whereArgs: [idBitacora],
      limit: 1,
    );
    if (rows.isEmpty) return;

    Map<String, dynamic> meta = {};
    final raw = rows.first['detalles']?.toString();
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final dec = jsonDecode(raw);
        if (dec is Map<String, dynamic>) meta = Map<String, dynamic>.from(dec);
      } catch (_) {}
    }

    final nowIso = DateTime.now().toIso8601String();
    meta['rechazado_por'] = SesionService.instance.nombre ?? 'Administración';
    meta['rechazado_en'] = nowIso;

    await db.update(
      'bitacora',
      {
        'accion': accionRechazada,
        'detalles': jsonEncode(meta),
        'updated_at': nowIso,
        'sincronizado': 0,
      },
      where: 'id_bitacora = ?',
      whereArgs: [idBitacora],
    );

    try {
      await SupabaseSyncService.instance.sincronizarAhora(forzarPull: false);
    } catch (_) {
      SupabaseSyncService.instance.notificarCambioLocal();
    }
    await NotificacionesCuotasService.instance.evaluarNotificaciones(
      dispararPopupsNuevos: false,
    );
  }

  /// Cambia la contraseña del usuario una vez que su solicitud fue aprobada y sigue vigente.
  /// Marca la solicitud como `completada` (un solo uso) y sincroniza con Supabase.
  Future<void> completarCambioPassword({
    required String idBitacora,
    required String idUsuario,
    required String nuevaPassword,
  }) async {
    final errorClave = ValidadorPassword.validar(
      nuevaPassword,
      obligatorio: true,
    );
    if (errorClave != null) {
      throw Exception(errorClave);
    }
    final clave = nuevaPassword;

    try {
      await SupabaseSyncService.instance.sincronizarAhora(forzarPull: true);
    } catch (_) {}

    final db = await DatabaseHelper.instance.database;
    final rows = await db.query(
      'bitacora',
      where: 'id_bitacora = ? AND id_registro = ?',
      whereArgs: [idBitacora, idUsuario],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw Exception('No se encontró la solicitud de restablecimiento.');
    }

    final item = fromBitacoraRow(rows.first);
    if (item == null || !item.estaAprobadaVigente()) {
      throw Exception(
        'La autorización expiró o ya fue utilizada. Solicita una nueva aprobación.',
      );
    }

    Map<String, dynamic> meta = {};
    final raw = rows.first['detalles']?.toString();
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final dec = jsonDecode(raw);
        if (dec is Map<String, dynamic>) meta = Map<String, dynamic>.from(dec);
      } catch (_) {}
    }

    final nowIso = DateTime.now().toIso8601String();
    final hash = DatabaseHelper.instance.hashPassword(clave);
    meta['completado_en'] = nowIso;

    await db.transaction((txn) async {
      await txn.update(
        'usuario',
        {
          'password': hash,
          'updated_at': nowIso,
          'sincronizado': 0,
        },
        where: 'id_usuario = ?',
        whereArgs: [idUsuario],
      );
      await txn.update(
        'bitacora',
        {
          'accion': accionCompletada,
          'detalles': jsonEncode(meta),
          'updated_at': nowIso,
          'sincronizado': 0,
        },
        where: 'id_bitacora = ?',
        whereArgs: [idBitacora],
      );
    });

    await limpiarSolicitudActivaGuardada();
    try {
      await SupabaseSyncService.instance.sincronizarAhora(forzarPull: false);
    } catch (_) {
      SupabaseSyncService.instance.notificarCambioLocal();
    }
  }
}
