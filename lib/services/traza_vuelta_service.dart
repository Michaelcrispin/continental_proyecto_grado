import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:latlong2/latlong.dart';
import 'package:sqflite/sqflite.dart';

import 'database_helper.dart';
import 'supabase_sync_service.dart';

/// Evidencia GPS real de una vuelta completada (fecha, hora de salida en Parada A,
/// hora de retorno en Parada B, hora de llegada final en Parada A, distancia y trazado).
class TrazaVuelta {
  final String idVuelta;
  final String idConductor;
  final String fecha; // YYYY-MM-DD
  final String? horaSalida; // HH:mm
  final String? horaPasoB; // HH:mm
  final String horaLlegada; // HH:mm
  final double distanciaM;
  final List<LatLng> puntos;

  const TrazaVuelta({
    required this.idVuelta,
    required this.idConductor,
    required this.fecha,
    this.horaSalida,
    this.horaPasoB,
    required this.horaLlegada,
    required this.distanciaM,
    required this.puntos,
  });

  bool get tieneTrazadoReal => puntos.length >= 2;

  /// Compacta el trazado a un máximo de [maxPuntos] preservando el primer y último punto.
  static List<LatLng> compactarPuntos(
    List<LatLng> entrada, {
    int maxPuntos = 600,
  }) {
    if (entrada.length <= maxPuntos || maxPuntos < 2) {
      return List<LatLng>.from(entrada);
    }
    final out = <LatLng>[];
    final paso = (entrada.length - 1) / (maxPuntos - 1);
    for (int i = 0; i < maxPuntos; i++) {
      final idx = (i * paso).round().clamp(0, entrada.length - 1);
      out.add(entrada[idx]);
    }
    return out;
  }

  Map<String, dynamic> toJson() {
    final compactos = compactarPuntos(puntos, maxPuntos: 600);
    return {
      'id_vuelta': idVuelta,
      'id_conductor': idConductor,
      'fecha': fecha,
      if (horaSalida != null && horaSalida!.isNotEmpty)
        'hora_salida': horaSalida,
      if (horaPasoB != null && horaPasoB!.isNotEmpty) 'hora_paso_b': horaPasoB,
      'hora_llegada': horaLlegada,
      'distancia_m': distanciaM.round(),
      'puntos': [
        for (final p in compactos)
          [
            double.parse(p.latitude.toStringAsFixed(5)),
            double.parse(p.longitude.toStringAsFixed(5)),
          ],
      ],
    };
  }

  String encode() => jsonEncode(toJson());

  static TrazaVuelta? fromJson(Map<String, dynamic> map) {
    final idVuelta = map['id_vuelta']?.toString() ?? '';
    if (idVuelta.isEmpty) return null;

    final rawPuntos = map['puntos'];
    final puntos = <LatLng>[];
    if (rawPuntos is List) {
      for (final item in rawPuntos) {
        if (item is List && item.length >= 2) {
          final lat = (item[0] as num?)?.toDouble();
          final lon = (item[1] as num?)?.toDouble();
          if (lat != null && lon != null) {
            puntos.add(LatLng(lat, lon));
          }
        }
      }
    }

    return TrazaVuelta(
      idVuelta: idVuelta,
      idConductor: map['id_conductor']?.toString() ?? '',
      fecha: map['fecha']?.toString() ?? '',
      horaSalida: map['hora_salida']?.toString(),
      horaPasoB: map['hora_paso_b']?.toString(),
      horaLlegada: map['hora_llegada']?.toString() ?? '',
      distanciaM: (map['distancia_m'] as num?)?.toDouble() ?? 0.0,
      puntos: puntos,
    );
  }

  static TrazaVuelta? decode(String? jsonStr) {
    if (jsonStr == null || jsonStr.isEmpty) return null;
    try {
      final decoded = jsonDecode(jsonStr);
      if (decoded is Map<String, dynamic>) {
        return fromJson(decoded);
      }
    } catch (_) {}
    return null;
  }
}

/// Persiste y consulta las trazas GPS de cada vuelta usando la tabla `configuracion`
/// (sincronizada automáticamente offline-first entre SQLite y Supabase, sin migraciones).
class TrazaVueltaService {
  TrazaVueltaService._internal();
  static final TrazaVueltaService instance = TrazaVueltaService._internal();

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 7)
    ..idleTimeout = const Duration(seconds: 12);

  static String claveParaVuelta(String idVuelta) => 'traza_vuelta_$idVuelta';

  /// Guarda la traza GPS de una vuelta en SQLite local y la empuja inmediatamente a Supabase.
  Future<void> guardarTraza(TrazaVuelta traza) async {
    if (traza.idVuelta.isEmpty) return;
    final clave = claveParaVuelta(traza.idVuelta);
    final valor = traza.encode();
    final nowIso = DateTime.now().toUtc().toIso8601String();

    try {
      final db = await DatabaseHelper.instance.database;
      await db.insert(
        'configuracion',
        {
          'clave': clave,
          'valor': valor,
          'descripcion': 'Trazado GPS real de vuelta completada',
          'created_at': nowIso,
          'updated_at': nowIso,
          'sincronizado': 0,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      SupabaseSyncService.instance.notificarCambioLocal();
    } catch (_) {}

    // Empuje directo inmediato a Supabase para visibilidad instantánea en Superadmin/Supervisor
    unawaited(_upsertRemoto(clave, valor, nowIso));
  }

  Future<void> _upsertRemoto(String clave, String valor, String nowIso) async {
    try {
      final uri = Uri.parse(
        '${SupabaseSyncService.supabaseUrl}/rest/v1/configuracion?on_conflict=clave',
      );
      final req = await _http.postUrl(uri);
      req.headers.set('apikey', SupabaseSyncService.supabaseAnonKey);
      req.headers.set(
        'Authorization',
        'Bearer ${SupabaseSyncService.supabaseAnonKey}',
      );
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('Prefer', 'resolution=merge-duplicates,return=minimal');

      req.add(utf8.encode(jsonEncode({
        'clave': clave,
        'valor': valor,
        'descripcion': 'Trazado GPS real de vuelta completada',
        'created_at': nowIso,
        'updated_at': nowIso,
        'sincronizado': 1,
      })));
      final resp = await req.close().timeout(const Duration(seconds: 8));
      await resp.drain<void>();
    } catch (_) {}
  }

  /// Obtiene las trazas GPS para una lista de [idsVuelta] (consulta SQLite primero y
  /// completa desde Supabase cualquier traza que todavía no esté en caché local).
  Future<Map<String, TrazaVuelta>> obtenerTrazasParaVueltas(
    List<String> idsVuelta,
  ) async {
    final idsLimpios =
        idsVuelta.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet().toList();
    if (idsLimpios.isEmpty) return const {};

    final resultado = <String, TrazaVuelta>{};
    final clavesBuscadas = {
      for (final id in idsLimpios) claveParaVuelta(id): id,
    };

    // 1. Buscar primero en SQLite local
    try {
      final db = await DatabaseHelper.instance.database;
      final placeholders =
          List.filled(clavesBuscadas.length, '?').join(',');
      final filas = await db.query(
        'configuracion',
        columns: ['clave', 'valor'],
        where: 'clave IN ($placeholders)',
        whereArgs: clavesBuscadas.keys.toList(),
      );
      for (final f in filas) {
        final clave = f['clave']?.toString() ?? '';
        final traza = TrazaVuelta.decode(f['valor']?.toString());
        final id = clavesBuscadas[clave];
        if (traza != null && id != null) {
          resultado[id] = traza;
        }
      }
    } catch (_) {}

    // 2. Consultar en Supabase solo las que falten localmente
    final faltantes = idsLimpios
        .where((id) => !resultado.containsKey(id))
        .map(claveParaVuelta)
        .toList();
    if (faltantes.isEmpty) return resultado;

    try {
      final listaIn = faltantes.map(Uri.encodeQueryComponent).join(',');
      final uri = Uri.parse(
        '${SupabaseSyncService.supabaseUrl}/rest/v1/configuracion?clave=in.($listaIn)&select=clave,valor,updated_at',
      );
      final req = await _http.getUrl(uri);
      req.headers.set('apikey', SupabaseSyncService.supabaseAnonKey);
      req.headers.set(
        'Authorization',
        'Bearer ${SupabaseSyncService.supabaseAnonKey}',
      );
      final resp = await req.close().timeout(const Duration(seconds: 7));
      final texto = await utf8.decodeStream(resp);
      if (resp.statusCode != 200) return resultado;

      final lista = jsonDecode(texto);
      if (lista is! List) return resultado;

      final db = await DatabaseHelper.instance.database;
      final nowIso = DateTime.now().toUtc().toIso8601String();

      for (final item in lista) {
        if (item is! Map<String, dynamic>) continue;
        final clave = item['clave']?.toString() ?? '';
        final valor = item['valor']?.toString();
        final traza = TrazaVuelta.decode(valor);
        final id = clavesBuscadas[clave];
        if (traza != null && id != null && valor != null) {
          resultado[id] = traza;
          // Guardar en caché local sin marcar para push
          try {
            await db.insert(
              'configuracion',
              {
                'clave': clave,
                'valor': valor,
                'descripcion': 'Trazado GPS real de vuelta completada',
                'created_at': item['updated_at']?.toString() ?? nowIso,
                'updated_at': item['updated_at']?.toString() ?? nowIso,
                'sincronizado': 1,
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
          } catch (_) {}
        }
      }
    } catch (_) {}

    return resultado;
  }
}
