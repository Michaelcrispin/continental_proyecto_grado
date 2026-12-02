import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/formato_moneda.dart';
import '../core/permisos.dart';
import 'database_helper.dart';
import 'recuperacion_password_service.dart';
import 'sesion_service.dart';
import 'supabase_sync_service.dart';

/// Modelo de notificación de Cuotas / Pasanaku / Reuniones (sin paréntesis en ningún texto).
class AvisoCuotaItem {
  final String id;
  final String tipo; // 'nueva_cuota' | 'pago' | 'reunion' | 'multa' | 'pasanaco_turno' | 'pasanaco_100' | 'cuota_hoy'
  final String titulo;
  final String cuerpo;
  final String fechaIso;
  final bool leida;

  const AvisoCuotaItem({
    required this.id,
    required this.tipo,
    required this.titulo,
    required this.cuerpo,
    required this.fechaIso,
    required this.leida,
  });
}

/// Servicio Singleton de Notificaciones de Cuotas tipo WhatsApp (barra superior de Android + campanita).
///
/// Cubre los 6 eventos solicitados (y elimina cualquier paréntesis para mantener un formato limpio):
/// 1. Nueva cuota creada (solo para roles que no crean cuotas; excluye superadmin, inspector, admin y tesorero/Hacienda)
/// 2. Pago registrado / Recibo listo
/// 3. Nueva reunión programada o multa por inasistencia
/// 4. Pasanaku: turno del conductor o entrega confirmada
/// 5. Pasanaku listo para entregar al 100% (para Hacienda / Admin / Inspector)
/// 6. Cuota habilitada hoy (solo cuando fecha_vencimiento <= hoy)
class NotificacionesCuotasService {
  NotificacionesCuotasService._internal();
  static final NotificacionesCuotasService instance =
      NotificacionesCuotasService._internal();

  /// Verdadero para roles que crean y gestionan cuotas (superadmin, inspector, admin, tesorero/Hacienda).
  static bool esRolCreadorDeCuotas(String? rol) {
    final r = (rol ?? '').toLowerCase().trim();
    return Permisos.puedeEditar(r, Permisos.moduloControlEconomico) ||
        r == 'hacienda';
  }

  /// Determina si el usuario con [rol] debe recibir avisos de "Nueva cuota creada".
  /// Quienes crean cuotas (superadmin, inspector, admin y tesorero/Hacienda) no la reciben.
  static bool debeRecibirNotificacionNuevaCuota(String? rol) {
    return !esRolCreadorDeCuotas(rol);
  }

  /// Parsea fechas en formato ISO-8601, 'YYYY-MM-DD HH:mm' o 'YYYY-MM-DD' a hora local.
  static DateTime? parseFechaLocal(String? raw) {
    if (raw == null) return null;
    final texto = raw.trim();
    if (texto.isEmpty) return null;
    final parsed = DateTime.tryParse(texto);
    if (parsed != null) {
      return parsed.isUtc ? parsed.toLocal() : parsed;
    }
    if (texto.length >= 10) {
      final soloFecha = DateTime.tryParse(texto.substring(0, 10));
      if (soloFecha != null) return soloFecha;
    }
    return null;
  }

  /// Verdadero si [fechaIso] corresponde al día de hoy o ocurrió en las últimas 6 horas.
  /// Evita que al iniciar sesión o sincronizar Supabase salten popups de eventos antiguos.
  static bool esEventoRecienteParaPopup(String? fechaIso, {DateTime? ahora}) {
    final ref = ahora ?? DateTime.now();
    final dt = parseFechaLocal(fechaIso);
    if (dt == null) return false;
    final mismoDia =
        dt.year == ref.year && dt.month == ref.month && dt.day == ref.day;
    if (mismoDia) return true;
    final diff = ref.difference(dt);
    return !diff.isNegative && diff <= const Duration(hours: 6);
  }

  /// Verdadero si [fechaIso] ocurrió dentro de los últimos [dias] días (inclusive).
  /// Evita mostrar en la bandeja eventos históricos viejos (pagos/cuotas/entregas pasadas).
  static bool esDentroDeUltimosDias(
    String? fechaIso, {
    int dias = 7,
    DateTime? ahora,
  }) {
    final ref = ahora ?? DateTime.now();
    final dt = parseFechaLocal(fechaIso);
    if (dt == null) return false;
    final inicioVentana = DateTime(
      ref.year,
      ref.month,
      ref.day,
    ).subtract(Duration(days: dias));
    return !dt.isBefore(inicioVentana);
  }

  /// Verdadero si una reunión sigue vigente (no cerrada/cancelada y su fecha/hora aún no pasó).
  static bool esReunionVigente(
    String? fechaRaw, {
    String? estado,
    DateTime? ahora,
  }) {
    final est = (estado ?? 'pendiente').toLowerCase().trim();
    if (est == 'cerrada' ||
        est == 'finalizada' ||
        est == 'completada' ||
        est == 'cancelada') {
      return false;
    }
    final ref = ahora ?? DateTime.now();
    final raw = (fechaRaw ?? '').trim();
    if (raw.isEmpty) return false;

    final dt = parseFechaLocal(raw);
    if (dt == null) return false;

    final tieneHora = raw.length >= 16 && raw.contains(':');
    if (tieneHora) {
      return !dt.isBefore(ref);
    }
    final hoyInicio = DateTime(ref.year, ref.month, ref.day);
    final fechaDia = DateTime(dt.year, dt.month, dt.day);
    return !fechaDia.isBefore(hoyInicio);
  }

  /// Limpia únicamente el estado en memoria al cerrar sesión (sin borrar SharedPreferences).
  void limpiarEstadoSesion() {
    avisosNotifier.value = const [];
    noLeidasNotifier.value = 0;
    ultimoPopupNotifier.value = null;
  }

  static const MethodChannel _channel =
      MethodChannel('continental/notificaciones');

  final ValueNotifier<List<AvisoCuotaItem>> avisosNotifier =
      ValueNotifier<List<AvisoCuotaItem>>([]);
  final ValueNotifier<int> noLeidasNotifier = ValueNotifier<int>(0);
  // Notificador para mostrar también un banner flotante tipo WhatsApp si la app aún no recompiló Kotlin
  final ValueNotifier<AvisoCuotaItem?> ultimoPopupNotifier =
      ValueNotifier<AvisoCuotaItem?>(null);

  bool _escuchando = false;
  bool _evaluando = false;
  Timer? _timerVerificacion;

  /// Limpia todos los paréntesis de un texto y los reemplaza por separadores limpios.
  static String _sinParentesis(String texto) {
    return texto
        .replaceAll('(', '· ')
        .replaceAll(')', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll('· ·', '·')
        .trim();
  }

  static String _fechaCorta(String? iso) {
    if (iso == null || iso.trim().length < 10) return 'Hoy';
    final s = iso.trim().substring(0, 10);
    final p = s.split('-');
    if (p.length != 3) return s;
    return '${p[2]}/${p[1]}/${p[0]}';
  }

  /// Inicia la escucha automática de cambios desde Supabase y evalúa los 6 tipos de notificaciones.
  void iniciar() {
    if (!_escuchando) {
      _escuchando = true;
      SupabaseSyncService.instance.cambiosRemotosNotifier.addListener(
        _onCambiosSupabase,
      );
      // Revisión periódica cada 4 segundos para detectar pagos/cuotas nuevas desde cualquier pantalla
      _timerVerificacion?.cancel();
      _timerVerificacion = Timer.periodic(const Duration(seconds: 4), (_) {
        unawaited(evaluarNotificaciones(dispararPopupsNuevos: true));
      });
    }
    try {
      _channel.invokeMethod('solicitarPermiso');
    } catch (_) {}
    unawaited(evaluarNotificaciones(dispararPopupsNuevos: true));
  }

  void _onCambiosSupabase() {
    unawaited(evaluarNotificaciones(dispararPopupsNuevos: true));
  }

  /// Dispara una notificación nativa en la barra superior de Android (con sonido y vibración).
  Future<void> lanzarNotificacionBarraAndroid({
    required String idUnico,
    required String titulo,
    required String cuerpo,
  }) async {
    final tituloLimpio = _sinParentesis(titulo);
    final cuerpoLimpio = _sinParentesis(cuerpo);
    final intId = idUnico.hashCode.abs() % 1000000;

    try {
      await _channel.invokeMethod('mostrarNotificacion', {
        'id': intId,
        'titulo': tituloLimpio,
        'cuerpo': cuerpoLimpio,
      });
    } catch (_) {
      // Respaldo sonoro/háptico si aún no se recompiló el canal nativo
      try {
        HapticFeedback.heavyImpact();
        SystemSound.play(SystemSoundType.alert);
      } catch (_) {}
    }

    ultimoPopupNotifier.value = AvisoCuotaItem(
      id: idUnico,
      tipo: 'popup',
      titulo: tituloLimpio,
      cuerpo: cuerpoLimpio,
      fechaIso: DateTime.now().toIso8601String(),
      leida: false,
    );
  }

  /// Evalúa las tablas reales de SQLite (sincronizadas con Supabase) para construir los 6 tipos de avisos.
  Future<void> evaluarNotificaciones({bool dispararPopupsNuevos = true}) async {
    if (_evaluando) return;
    final idUsuario = SesionService.instance.idUsuario;
    if (idUsuario == null || idUsuario.isEmpty) {
      avisosNotifier.value = const [];
      noLeidasNotifier.value = 0;
      return;
    }

    _evaluando = true;
    try {
      final db = await DatabaseHelper.instance.database;
      final prefs = await SharedPreferences.getInstance();
      final keyAnunciadas = 'notif_anunciadas_v3_$idUsuario';
      final keyLeidas = 'notif_leidas_$idUsuario';
      final keyInicializado = 'notif_init_v3_$idUsuario';

      final anunciadas = (prefs.getStringList(keyAnunciadas) ?? <String>[]).toSet();
      final leidas = (prefs.getStringList(keyLeidas) ?? <String>[]).toSet();
      final yaInicializado = prefs.getBool(keyInicializado) ?? false;

      final idConductor = SesionService.instance.idConductor;
      final rol = (SesionService.instance.rol ?? '').toLowerCase().trim();
      final esDirectivaHacienda = esRolCreadorDeCuotas(rol);
      final ahora = DateTime.now();
      final hoyStr =
          '${ahora.year.toString().padLeft(4, '0')}-${ahora.month.toString().padLeft(2, '0')}-${ahora.day.toString().padLeft(2, '0')}';

      final List<Map<String, String>> crudos = [];

      // =========================================================================
      // 1. NUEVA CUOTA CREADA (tipos de cuota activos recientes)
      //    No se muestra a roles que crean cuotas (superadmin, inspector, admin,
      //    tesorero/Secretario de Hacienda).
      // =========================================================================
      if (debeRecibirNotificacionNuevaCuota(rol)) {
        try {
          final tipos = await db.query(
            'tipo_cuota',
            where: 'activo = 1',
            orderBy: 'created_at DESC',
            limit: 10,
          );
          for (final t in tipos) {
            final idTipo = t['id_tipo_cuota']?.toString() ?? '';
            final nombre = _sinParentesis(t['nombre']?.toString() ?? 'Cuota');
            final cat = (t['categoria']?.toString() ?? '').toLowerCase();
            final monto = (t['monto_sugerido'] as num?)?.toDouble() ?? 0.0;
            final fechaC = t['created_at']?.toString() ?? '';
            if (idTipo.isEmpty || cat == 'multa') continue;
            if (!esDentroDeUltimosDias(fechaC, dias: 7, ahora: ahora)) continue;

            crudos.add({
              'id': 'nueva_cuota_$idTipo',
              'tipo': 'nueva_cuota',
              'titulo': 'Nueva cuota en Continental',
              'cuerpo': _sinParentesis(
                'Se creó $nombre · ${formatearBs(monto)} · Revisa tus cuotas',
              ),
              'fecha': fechaC,
              'permitir_popup':
                  esEventoRecienteParaPopup(fechaC, ahora: ahora) ? '1' : '0',
            });
          }
        } catch (_) {}
      }

      // =========================================================================
      // 2. PAGO REGISTRADO / RECIBO LISTO (para el conductor autenticado)
      // =========================================================================
      if (idConductor != null && idConductor.isNotEmpty) {
        try {
          final pagos = await db.rawQuery('''
            SELECT p.id_pago, p.monto, p.metodo, p.fecha, p.created_at,
                   t.nombre AS tipo_nombre, q.concepto
            FROM pago p
            JOIN cuota q ON q.id_cuota = p.id_cuota
            JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
            WHERE q.id_conductor = ?
            ORDER BY p.created_at DESC
            LIMIT 8
          ''', [idConductor]);

          for (final p in pagos) {
            final idPago = p['id_pago']?.toString() ?? '';
            final monto = (p['monto'] as num?)?.toDouble() ?? 0.0;
            final metodo = (p['metodo']?.toString() ?? 'efectivo').toUpperCase();
            final nombre = _sinParentesis(
              p['tipo_nombre']?.toString() ?? p['concepto']?.toString() ?? 'Cuota',
            );
            final fechaP =
                p['created_at']?.toString() ?? p['fecha']?.toString() ?? '';
            if (idPago.isEmpty) continue;
            if (!esDentroDeUltimosDias(fechaP, dias: 7, ahora: ahora)) continue;

            crudos.add({
              'id': 'pago_$idPago',
              'tipo': 'pago',
              'titulo': 'Pago registrado',
              'cuerpo': _sinParentesis(
                'Pagaste ${formatearBs(monto)} de $nombre · Método $metodo · Recibo disponible',
              ),
              'fecha': fechaP,
              'permitir_popup':
                  esEventoRecienteParaPopup(fechaP, ahora: ahora) ? '1' : '0',
            });
          }
        } catch (_) {}
      }

      // =========================================================================
      // 3. NUEVA REUNIÓN PROGRAMADA (solo vigentes/futuras) Y MULTA POR INASISTENCIA
      // =========================================================================
      try {
        final reuniones = await db.rawQuery('''
          SELECT * FROM reunion
          WHERE LOWER(COALESCE(estado, 'pendiente')) NOT IN ('cerrada', 'finalizada', 'completada', 'cancelada')
          ORDER BY created_at DESC
          LIMIT 10
        ''');
        for (final r in reuniones) {
          final idReu = r['id_reunion']?.toString() ?? '';
          final tema = _sinParentesis(r['tema']?.toString() ?? 'Reunión sindical');
          final fechaRaw = r['fecha']?.toString().trim() ?? '';
          final estadoReu = r['estado']?.toString();
          if (idReu.isEmpty) continue;
          if (!esReunionVigente(fechaRaw, estado: estadoReu, ahora: ahora)) {
            continue;
          }

          final fechaTxt = _fechaCorta(fechaRaw);
          final horaTxt = fechaRaw.length >= 16 ? fechaRaw.substring(11, 16) : '';
          final fechaCreacion = r['created_at']?.toString() ?? '';

          crudos.add({
            'id': 'reunion_$idReu',
            'tipo': 'reunion',
            'titulo': 'Nueva reunión programada',
            'cuerpo': _sinParentesis(
              horaTxt.isNotEmpty
                  ? '$tema · Fecha $fechaTxt · Hora $horaTxt'
                  : '$tema · Fecha $fechaTxt',
            ),
            'fecha': fechaCreacion.isNotEmpty ? fechaCreacion : fechaRaw,
            'permitir_popup':
                esEventoRecienteParaPopup(fechaCreacion, ahora: ahora)
                    ? '1'
                    : '0',
          });
        }
      } catch (_) {}

      if (idConductor != null && idConductor.isNotEmpty) {
        try {
          final multas = await db.rawQuery('''
            SELECT q.id_cuota, q.monto, q.monto_pagado, q.concepto, q.created_at, t.nombre AS tipo_nombre
            FROM cuota q
            JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
            WHERE q.id_conductor = ?
              AND LOWER(COALESCE(t.categoria, '')) = 'multa'
              AND LOWER(COALESCE(q.estado, 'pendiente')) != 'anulada'
              AND (q.monto - COALESCE(q.monto_pagado, 0)) > 0.01
            ORDER BY q.created_at DESC
            LIMIT 5
          ''', [idConductor]);

          for (final m in multas) {
            final idCuota = m['id_cuota']?.toString() ?? '';
            final monto = (m['monto'] as num?)?.toDouble() ?? 50.0;
            final motivo = _sinParentesis(
              m['concepto']?.toString() ??
                  m['tipo_nombre']?.toString() ??
                  'Inasistencia a reunión',
            );
            final fechaM = m['created_at']?.toString() ?? '';
            if (idCuota.isEmpty) continue;

            crudos.add({
              'id': 'multa_$idCuota',
              'tipo': 'multa',
              'titulo': 'Multa por inasistencia',
              'cuerpo': _sinParentesis(
                'Se registró multa de ${formatearBs(monto)} · $motivo · Revisa tus cuotas',
              ),
              'fecha': fechaM.isNotEmpty ? fechaM : hoyStr,
              'permitir_popup':
                  esEventoRecienteParaPopup(fechaM, ahora: ahora) ? '1' : '0',
            });
          }
        } catch (_) {}
      }

      // =========================================================================
      // 4. PASANAKU: TU TURNO O ENTREGA CONFIRMADA (para el conductor beneficiario)
      // =========================================================================
      if (idConductor != null && idConductor.isNotEmpty) {
        try {
          final misRondas = await db.rawQuery('''
            SELECT r.id_ronda, r.numero_ronda, r.fecha_limite, r.fecha_entrega_programada,
                   r.estado, r.updated_at, r.monto_total, p.nombre AS pasanaco_nombre, p.monto_aporte
            FROM ronda_pasanaco r
            JOIN pasanaco p ON p.id_pasanaco = r.id_pasanaco
            WHERE r.id_conductor_beneficiario = ?
            ORDER BY r.numero_ronda ASC
          ''', [idConductor]);

          for (final r in misRondas) {
            final idRonda = r['id_ronda']?.toString() ?? '';
            final nro = (r['numero_ronda'] as num?)?.toInt() ?? 1;
            final est = (r['estado']?.toString() ?? '').toLowerCase();
            final fLim = (r['fecha_limite']?.toString() ?? '').trim();
            final fEnt = (r['fecha_entrega_programada'] ?? r['fecha_limite'])?.toString();
            final montoPozo = (r['monto_total'] as num?)?.toDouble() ??
                (r['monto_aporte'] as num?)?.toDouble() ??
                0.0;
            final fCortaLim = fLim.length >= 10 ? fLim.substring(0, 10) : fLim;

            if (est == 'entregada' || est == 'pagada' || est == 'completada') {
              final fechaAct = r['updated_at']?.toString() ?? '';
              if (!esDentroDeUltimosDias(fechaAct, dias: 7, ahora: ahora)) {
                continue;
              }
              crudos.add({
                'id': 'pasanaco_entregado_$idRonda',
                'tipo': 'pasanaco_turno',
                'titulo': 'Pasanaku entregado',
                'cuerpo': _sinParentesis(
                  'Se confirmó la entrega de tu Pasanaku · Ronda $nro · ${formatearBs(montoPozo)}',
                ),
                'fecha': fechaAct,
                'permitir_popup':
                    esEventoRecienteParaPopup(fechaAct, ahora: ahora)
                        ? '1'
                        : '0',
              });
            } else if (fCortaLim.isEmpty || fCortaLim.compareTo(hoyStr) <= 0) {
              crudos.add({
                'id': 'pasanaco_turno_$idRonda',
                'tipo': 'pasanaco_turno',
                'titulo': 'Es tu turno del Pasanaku',
                'cuerpo': _sinParentesis(
                  'Ronda $nro · Recibes ${formatearBs(montoPozo)} · Fecha ${_fechaCorta(fEnt)}',
                ),
                'fecha': fLim.isNotEmpty ? fLim : hoyStr,
                'permitir_popup': fCortaLim == hoyStr ? '1' : '0',
              });
            }
          }
        } catch (_) {}
      }

      // =========================================================================
      // 5. PASANAKU LISTO PARA ENTREGAR AL 100% (para Hacienda / Admin / Inspector)
      // =========================================================================
      if (esDirectivaHacienda) {
        try {
          final rondasActivas = await db.rawQuery('''
            SELECT r.id_ronda, r.id_pasanaco, r.numero_ronda, r.fecha_limite, r.estado,
                   p.nombre AS pasanaco_nombre, c.nombre AS beneficiario_nombre
            FROM ronda_pasanaco r
            JOIN pasanaco p ON p.id_pasanaco = r.id_pasanaco
            LEFT JOIN conductor c ON c.id_conductor = r.id_conductor_beneficiario
            WHERE LOWER(COALESCE(r.estado, 'pendiente')) = 'pendiente'
          ''');

          for (final r in rondasActivas) {
            final idRonda = r['id_ronda']?.toString() ?? '';
            final nro = (r['numero_ronda'] as num?)?.toInt() ?? 1;
            final fLim = (r['fecha_limite']?.toString() ?? '').trim();
            final fCortaLim = fLim.length >= 10 ? fLim.substring(0, 10) : fLim;
            if (idRonda.isEmpty ||
                (fCortaLim.isNotEmpty && fCortaLim.compareTo(hoyStr) > 0)) {
              continue;
            }

            final cuotasRonda = await db.query(
              'cuota',
              columns: ['monto', 'monto_pagado'],
              where: "id_ronda = ? AND LOWER(COALESCE(estado, 'pendiente')) != 'anulada'",
              whereArgs: [idRonda],
            );
            if (cuotasRonda.isEmpty) continue;

            final todosPagaron = cuotasRonda.every((q) {
              final m = (q['monto'] as num?)?.toDouble() ?? 0.0;
              final pg = (q['monto_pagado'] as num?)?.toDouble() ?? 0.0;
              return m > 0 && (m - pg) <= 0.01;
            });

            if (todosPagaron) {
              final benef = _sinParentesis(
                r['beneficiario_nombre']?.toString() ?? 'Beneficiario',
              );
              crudos.add({
                'id': 'pasanaco_100_$idRonda',
                'tipo': 'pasanaco_100',
                'titulo': 'Ronda de Pasanaku completa',
                'cuerpo': _sinParentesis(
                  'Todos los participantes pagaron la Ronda $nro · Beneficiario $benef · Ya puedes realizar la entrega',
                ),
                'fecha': hoyStr,
                'permitir_popup': '1',
              });
            }
          }
        } catch (_) {}
      }

      // =========================================================================
      // 6. CUOTA HABILITADA HOY (solo cuando fecha_vencimiento <= hoy y sigue pendiente)
      //    El popup solo suena el día en que vence hoy; las atrasadas quedan en la bandeja.
      // =========================================================================
      if (idConductor != null && idConductor.isNotEmpty) {
        try {
          final habilitadasHoy = await db.rawQuery('''
            SELECT q.id_cuota, q.monto, q.monto_pagado, q.concepto, q.fecha_vencimiento,
                   t.nombre AS tipo_nombre
            FROM cuota q
            JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
            WHERE q.id_conductor = ?
              AND t.activo = 1
              AND LOWER(COALESCE(q.estado, 'pendiente')) != 'anulada'
              AND (q.monto - COALESCE(q.monto_pagado, 0)) > 0.01
              AND q.fecha_vencimiento IS NOT NULL
              AND SUBSTR(TRIM(q.fecha_vencimiento), 1, 10) <= ?
            ORDER BY q.fecha_vencimiento DESC
            LIMIT 6
          ''', [idConductor, hoyStr]);

          for (final q in habilitadasHoy) {
            final idCuota = q['id_cuota']?.toString() ?? '';
            final m = (q['monto'] as num?)?.toDouble() ?? 0.0;
            final pg = (q['monto_pagado'] as num?)?.toDouble() ?? 0.0;
            final saldo = (m - pg).clamp(0.0, double.infinity);
            final concepto = _sinParentesis(
              q['concepto']?.toString() ?? q['tipo_nombre']?.toString() ?? 'Cuota',
            );
            final fVenc = (q['fecha_vencimiento']?.toString() ?? hoyStr).trim();
            final fCorta = fVenc.length >= 10 ? fVenc.substring(0, 10) : fVenc;
            if (idCuota.isEmpty) continue;

            final esDeHoy = fCorta == hoyStr;
            crudos.add({
              'id': 'cuota_hab_${idCuota}_$fCorta',
              'tipo': 'cuota_hoy',
              'titulo': esDeHoy ? 'Cuota habilitada hoy' : 'Cuota pendiente de pago',
              'cuerpo': _sinParentesis(
                esDeHoy
                    ? 'Hoy toca pagar $concepto · ${formatearBs(saldo)}'
                    : 'Tienes pendiente $concepto · Fecha ${_fechaCorta(fCorta)} · ${formatearBs(saldo)}',
              ),
              'fecha': fVenc,
              'permitir_popup': esDeHoy ? '1' : '0',
            });
          }
        } catch (_) {}
      }

      // =========================================================================
      // 7. SOLICITUDES DE CAMBIO DE CONTRASEÑA
      //    Solo para Administración (superadmin, inspector, admin).
      //    Se excluye explícitamente a tesorero/Hacienda, supervisor y conductor.
      // =========================================================================
      if (RecuperacionPasswordService.puedeGestionarSolicitudes(rol)) {
        try {
          final solicitudes = await db.query(
            'bitacora',
            where: 'tabla = ? AND accion = ?',
            whereArgs: [
              RecuperacionPasswordService.tablaUsuario,
              RecuperacionPasswordService.accionPendiente,
            ],
            orderBy: 'created_at DESC',
            limit: 10,
          );
          for (final row in solicitudes) {
            final sol = RecuperacionPasswordService.fromBitacoraRow(
              row,
              ahora: ahora,
            );
            if (sol == null || sol.estado != 'pendiente') continue;
            final fechaSol = sol.createdAt.isNotEmpty ? sol.createdAt : hoyStr;

            crudos.add({
              'id': 'solicitud_pass_${sol.idBitacora}',
              'tipo': 'solicitud_password',
              'titulo': 'Solicitud de contraseña',
              'cuerpo': _sinParentesis(
                '${sol.nombre} · ${sol.etiquetaIdentificador} · Solicitó restablecer su contraseña',
              ),
              'fecha': fechaSol,
              'permitir_popup':
                  esEventoRecienteParaPopup(sol.createdAt, ahora: ahora)
                      ? '1'
                      : '0',
            });
          }
        } catch (_) {}
      }

      // Ordenar priorizando eventos recientes (solicitudes, pagos y nuevas cuotas primero, luego por timestamp descendente)
      int prioridadTipo(String? t) {
        switch (t) {
          case 'solicitud_password':
          case 'pago':
            return 0;
          case 'nueva_cuota':
            return 1;
          case 'pasanaco_turno':
          case 'pasanaco_100':
            return 2;
          case 'multa':
          case 'reunion':
            return 3;
          default:
            return 4;
        }
      }

      crudos.sort((a, b) {
        final cmpF = (b['fecha'] ?? '').compareTo(a['fecha'] ?? '');
        if (cmpF != 0) return cmpF;
        return prioridadTipo(a['tipo']).compareTo(prioridadTipo(b['tipo']));
      });

      final nuevosParaPopup = <Map<String, String>>[];
      bool cambioAnunciadas = false;
      for (final item in crudos) {
        final id = item['id']!;
        if (!anunciadas.contains(id)) {
          anunciadas.add(id);
          cambioAnunciadas = true;
          if (dispararPopupsNuevos && item['permitir_popup'] == '1') {
            nuevosParaPopup.add(item);
          }
        }
      }

      if (cambioAnunciadas) {
        await prefs.setStringList(keyAnunciadas, anunciadas.toList());
      }

      // Al disparar popups, dar prioridad máxima a pagos recién registrados y nuevas cuotas
      nuevosParaPopup.sort((a, b) {
        final cmpP =
            prioridadTipo(a['tipo']).compareTo(prioridadTipo(b['tipo']));
        if (cmpP != 0) return cmpP;
        return (b['fecha'] ?? '').compareTo(a['fecha'] ?? '');
      });

      if (nuevosParaPopup.isNotEmpty) {
        // Solo los eventos vigentes y recientes (permitir_popup == '1') llegan aquí.
        final maxPopups = yaInicializado ? 3 : 1;
        for (final nuevo in nuevosParaPopup.take(maxPopups)) {
          await lanzarNotificacionBarraAndroid(
            idUnico: nuevo['id']!,
            titulo: nuevo['titulo']!,
            cuerpo: nuevo['cuerpo']!,
          );
        }
      }

      if (!yaInicializado) {
        await prefs.setBool(keyInicializado, true);
      }

      final listaFinal = crudos.map((c) {
        final id = c['id']!;
        return AvisoCuotaItem(
          id: id,
          tipo: c['tipo'] ?? 'nueva_cuota',
          titulo: _sinParentesis(c['titulo'] ?? ''),
          cuerpo: _sinParentesis(c['cuerpo'] ?? ''),
          fechaIso: c['fecha'] ?? hoyStr,
          leida: leidas.contains(id),
        );
      }).toList();

      avisosNotifier.value = listaFinal;
      noLeidasNotifier.value = listaFinal.where((a) => !a.leida).length;
    } catch (e) {
      debugPrint('NotificacionesCuotasService error: $e');
    } finally {
      _evaluando = false;
    }
  }

  /// Marca una notificación específica como leída.
  Future<void> marcarComoLeida(String idAviso) async {
    final idUsuario = SesionService.instance.idUsuario;
    if (idUsuario == null) return;
    final prefs = await SharedPreferences.getInstance();
    final keyLeidas = 'notif_leidas_$idUsuario';
    final leidas = (prefs.getStringList(keyLeidas) ?? <String>[]).toSet()
      ..add(idAviso);
    await prefs.setStringList(keyLeidas, leidas.toList());
    await evaluarNotificaciones(dispararPopupsNuevos: false);
  }

  /// Marca todas las notificaciones actuales como leídas.
  Future<void> marcarTodasComoLeidas() async {
    final idUsuario = SesionService.instance.idUsuario;
    if (idUsuario == null) return;
    final prefs = await SharedPreferences.getInstance();
    final keyLeidas = 'notif_leidas_$idUsuario';
    final leidas = (prefs.getStringList(keyLeidas) ?? <String>[]).toSet();
    for (final a in avisosNotifier.value) {
      leidas.add(a.id);
    }
    await prefs.setStringList(keyLeidas, leidas.toList());
    await evaluarNotificaciones(dispararPopupsNuevos: false);
  }
}
