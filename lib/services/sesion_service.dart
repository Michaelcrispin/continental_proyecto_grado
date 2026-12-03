import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/usuario_model.dart';
import '../screens/login_screen.dart';
import 'database_helper.dart';
import 'notificaciones_cuotas_service.dart';
import 'ubicacion_vivo_service.dart';

/// Servicio Singleton para la gestión y persistencia de la sesión de usuario.
///
/// Guarda en memoria y en SharedPreferences los datos esenciales del usuario autenticado:
/// - [idUsuario]
/// - [rol] ('superadmin', 'inspector', 'admin', 'supervisor', 'tesorero', 'conductor')
/// - [nombre]
/// - [idConductor] (si el rol es conductor, obtenido de la tabla 'conductor')
class SesionService {
  SesionService._internal();
  static final SesionService instance = SesionService._internal();

  // Claves de SharedPreferences
  static const _kSesionActiva = 'sesion_activa';
  static const _kIdUsuario = 'sesion_id_usuario';
  static const _kRol = 'sesion_rol';
  static const _kNombre = 'sesion_nombre';
  static const _kGmail = 'sesion_gmail';
  static const _kIdConductor = 'sesion_id_conductor';
  static const _kCi = 'sesion_ci';

  // Datos en memoria de la sesión activa
  String? _idUsuario;
  String? _rol;
  String? _nombre;
  String? _gmail;
  String? _idConductor;
  String? _ci;

  // Getters públicos
  String? get idUsuario => _idUsuario;
  String? get rol => _rol;
  String? get nombre => _nombre;
  String? get gmail => _gmail;
  String? get idConductor => _idConductor;
  String? get ci => _ci;

  bool get estaAutenticado => _idUsuario != null;
  bool get esSuperadmin => _rol == 'superadmin';
  // El rol 'inspector' controla asistencia, vueltas, sanciones y GPS (sin gestión de cuotas ni Directorio)
  bool get esInspector => _rol == 'inspector';
  bool get esAccesoTotal => esSuperadmin;
  bool get esAdmin => _rol == 'admin';
  bool get esSupervisor => _rol == 'supervisor';
  bool get esConductor => _rol == 'conductor';
  bool get esTesorero => _rol == 'tesorero';

  /// Verdadero para roles que en módulos operativos (Asistencia, Vueltas y Sanciones)
  /// deben ver únicamente la vista de conductor sin poder modificar registros de otros.
  /// El Secretario de Hacienda (tesorero) solo gestiona y modifica el módulo de Cuotas.
  bool get usaVistaConductorOperativa => esConductor || esTesorero;

  /// Guarda la sesión del usuario al iniciar sesión exitosamente.
  Future<void> iniciarSesion(Map<String, dynamic> usuarioMap) async {
    _idUsuario = usuarioMap['id_usuario']?.toString();
    _rol = usuarioMap['rol']?.toString();
    _nombre = usuarioMap['nombre']?.toString();
    _gmail = usuarioMap['gmail']?.toString();
    _idConductor = null;
    _ci = null;

    // Si el usuario tiene ficha de conductor asociada, la vinculamos a la sesión
    if (_idUsuario != null) {
      final conductor = await DatabaseHelper.instance.conductorDeUsuario(_idUsuario!);
      if (conductor != null) {
        _idConductor = conductor['id_conductor']?.toString();
        _ci = conductor['ci']?.toString();
      }
    }

    // Mantenemos sincronizado el modelo Usuario existente
    Usuario.currentUser = Usuario.fromMap({
      ...usuarioMap,
      'ci': _ci,
      'id_conductor': _idConductor,
    });

    // Persistir en SharedPreferences
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kSesionActiva, true);
    await prefs.setString(_kIdUsuario, _idUsuario ?? '');
    await prefs.setString(_kRol, _rol ?? '');
    await prefs.setString(_kNombre, _nombre ?? '');
    await prefs.setString(_kGmail, _gmail ?? '');
    await prefs.setString(_kIdConductor, _idConductor ?? '');
    await prefs.setString(_kCi, _ci ?? '');

    // Activar transmisión GPS en vivo hacia Supabase si la cuenta tiene ficha de conductor
    unawaited(UbicacionVivoService.instance.iniciarTransmisionSiEsConductor());
    // Iniciar monitoreo de las 6 notificaciones de Cuotas/Pasanaku/Reuniones en barra Android
    NotificacionesCuotasService.instance.iniciar();
  }

  /// Carga la sesión persistida desde SharedPreferences al abrir la app.
  /// Valida en la base de datos local SQLite que la cuenta siga existiendo y activa.
  /// Devuelve true si la sesión es válida y se restauró; false en caso contrario.
  Future<bool> cargarSesion() async {
    final prefs = await SharedPreferences.getInstance();
    final tieneSesion = prefs.getBool(_kSesionActiva) ?? false;

    if (!tieneSesion) return false;

    final id = prefs.getString(_kIdUsuario);
    if (id == null || id.isEmpty) return false;

    // Verificar en SQLite si la cuenta aún existe y está activa.
    // Si el UUID fue reconciliado con Supabase, buscar por gmail o CI guardado.
    Map<String, dynamic>? usuario =
        await DatabaseHelper.instance.obtener('usuario', id);
    if (usuario == null) {
      final db = await DatabaseHelper.instance.database;
      final gmailGuardado = (prefs.getString(_kGmail) ?? _gmail ?? '').trim().toLowerCase();
      final ciGuardado = (prefs.getString(_kCi) ?? _ci ?? '').trim();

      if (gmailGuardado.isNotEmpty) {
        final porGmail = await db.query(
          'usuario',
          where: 'LOWER(gmail) = ?',
          whereArgs: [gmailGuardado],
          limit: 1,
        );
        if (porGmail.isNotEmpty) usuario = porGmail.first;
      }
      if (usuario == null && ciGuardado.isNotEmpty) {
        final porCi = await db.rawQuery('''
          SELECT u.* FROM usuario u
          JOIN conductor c ON c.id_usuario = u.id_usuario
          WHERE c.ci = ? OR c.ci_normalizado = ?
          LIMIT 1
        ''', [ciGuardado, ciGuardado]);
        if (porCi.isNotEmpty) usuario = porCi.first;
      }
    }

    if (usuario == null || usuario['estado'] != 'activo') {
      await cerrarSesion();
      return false;
    }

    // Restaurar datos en memoria
    _idUsuario = usuario['id_usuario']?.toString();
    _rol = usuario['rol']?.toString();
    _nombre = usuario['nombre']?.toString();
    _gmail = usuario['gmail']?.toString();
    _idConductor = null;
    _ci = null;

    // Vincular ficha de conductor si existe
    if (_idUsuario != null) {
      final conductor = await DatabaseHelper.instance.conductorDeUsuario(_idUsuario!);
      if (conductor != null) {
        _idConductor = conductor['id_conductor']?.toString();
        _ci = conductor['ci']?.toString();
      }
    }

    // Actualizar SharedPreferences por si los UUIDs fueron reconciliados con Supabase
    await prefs.setString(_kIdUsuario, _idUsuario ?? '');
    await prefs.setString(_kRol, _rol ?? '');
    await prefs.setString(_kNombre, _nombre ?? '');
    await prefs.setString(_kGmail, _gmail ?? '');
    await prefs.setString(_kIdConductor, _idConductor ?? '');
    await prefs.setString(_kCi, _ci ?? '');

    // Sincronizar modelo global
    Usuario.currentUser = Usuario.fromMap({
      ...usuario,
      'ci': _ci,
      'id_conductor': _idConductor,
    });

    // Reanudar transmisión GPS en vivo si la sesión restaurada pertenece a un conductor
    unawaited(UbicacionVivoService.instance.iniciarTransmisionSiEsConductor());
    // Reanudar monitoreo de notificaciones de Cuotas/Pasanaku/Reuniones
    NotificacionesCuotasService.instance.iniciar();

    return true;
  }

  /// Actualiza en caliente los UUIDs de la sesión activa cuando `SupabaseSyncService`
  /// reconcilia el ID local con el ID canónico de Supabase, sin cerrar ni perder el rol.
  Future<void> actualizarIdsReconciliados({
    String? oldIdUsuario,
    String? newIdUsuario,
    String? oldIdConductor,
    String? newIdConductor,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    bool cambio = false;

    if (oldIdUsuario != null &&
        newIdUsuario != null &&
        (_idUsuario == oldIdUsuario ||
            prefs.getString(_kIdUsuario) == oldIdUsuario)) {
      _idUsuario = newIdUsuario;
      await prefs.setString(_kIdUsuario, newIdUsuario);
      cambio = true;
    }

    if (oldIdConductor != null &&
        newIdConductor != null &&
        (_idConductor == oldIdConductor ||
            prefs.getString(_kIdConductor) == oldIdConductor)) {
      _idConductor = newIdConductor;
      await prefs.setString(_kIdConductor, newIdConductor);
      cambio = true;
    }

    if (cambio) {
      await cargarSesion();
    }
  }

  /// Cierra la sesión activa, borra únicamente las claves de sesión y opcionalmente redirige al login.
  /// Conserva el historial de notificaciones anunciadas/leídas por usuario para no repetir avisos pasados.
  Future<void> cerrarSesion([BuildContext? context]) async {
    UbicacionVivoService.instance.detenerTransmision();
    NotificacionesCuotasService.instance.limpiarEstadoSesion();
    _idUsuario = null;
    _rol = null;
    _nombre = null;
    _gmail = null;
    _idConductor = null;
    _ci = null;
    Usuario.currentUser = null;

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kSesionActiva);
    await prefs.remove(_kIdUsuario);
    await prefs.remove(_kRol);
    await prefs.remove(_kNombre);
    await prefs.remove(_kGmail);
    await prefs.remove(_kIdConductor);
    await prefs.remove(_kCi);

    if (context != null && context.mounted) {
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (_) => const LoginScreen()),
        (route) => false,
      );
    }
  }
}
