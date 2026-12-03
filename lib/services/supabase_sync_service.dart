import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import 'database_helper.dart';
import 'sesion_service.dart';

/// Timestamp fijo de las semillas iniciales para que ningún celular recién
/// instalado sobrescriba cambios reales hechos previamente en otros celulares.
const String kSupabaseSeedTimestamp = '2026-11-01T00:00:00.000';

/// Servicio Singleton de Sincronización Bidireccional y Tiempo Real con Supabase.
///
/// Características:
/// - Offline-First: la app lee y escribe primero en SQLite local (funciona sin internet)
///   y sincroniza automáticamente con Supabase en cuanto hay conexión.
/// - Captura automática mediante Triggers SQLite (`AFTER UPDATE` y `AFTER DELETE`)
///   para que cualquier cambio o eliminación en las 19 tablas se replique en la nube.
/// - Reconciliación inteligente de llaves naturales (`ci`, `gmail`, `placa`, `nombre`,
///   `orden`, `nro_recibo`) para evitar duplicados entre dispositivos.
/// - Tiempo Real vía WebSocket (Supabase Realtime) + poleo periódico de respaldo.
class SupabaseSyncService {
  SupabaseSyncService._internal();
  static final SupabaseSyncService instance = SupabaseSyncService._internal();

  static const String supabaseUrl = 'https://lfutcajfghtkdjmbmnrb.supabase.co';
  static const String supabaseAnonKey =
      'sb_publishable_YyF1s616odc6aJXBbaUoaw_PCOAv8jT';

  /// Notificador que incrementa cada vez que llegan cambios nuevos desde otros
  /// dispositivos a través de Supabase, permitiendo refrescar las pantallas activas.
  final ValueNotifier<int> cambiosRemotosNotifier = ValueNotifier<int>(0);

  /// Orden estricto Padre -> Hijo para respetar llaves foráneas al insertar/actualizar.
  static const List<String> _tablasOrdenadas = [
    'usuario',
    'conductor',
    'automovil',
    'conductor_automovil',
    'punto_de_control',
    'horario',
    'asistencia',
    'sancion',
    'vueltas',
    'tipo_cuota',
    'reunion',
    'asistencia_reunion',
    'pasanaco',
    'participante_pasanaco',
    'ronda_pasanaco',
    'cuota',
    'pago',
    'configuracion',
    'bitacora',
  ];

  /// Llave primaria de cada tabla (para `conductor_automovil` es compuesta).
  static const Map<String, String> _pkTabla = {
    'usuario': 'id_usuario',
    'conductor': 'id_conductor',
    'automovil': 'id_auto',
    'conductor_automovil': 'id_conductor,id_auto',
    'punto_de_control': 'id_punto',
    'horario': 'id_horario',
    'asistencia': 'id_asistencia',
    'sancion': 'id_sancion',
    'vueltas': 'id_vuelta',
    'tipo_cuota': 'id_tipo_cuota',
    'reunion': 'id_reunion',
    'asistencia_reunion': 'id_asistencia_reunion',
    'pasanaco': 'id_pasanaco',
    'participante_pasanaco': 'id_participante',
    'ronda_pasanaco': 'id_ronda',
    'cuota': 'id_cuota',
    'pago': 'id_pago',
    'configuracion': 'clave',
    'bitacora': 'id_bitacora',
  };

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..idleTimeout = const Duration(seconds: 15);

  bool _inicializado = false;
  bool _sincronizando = false;
  bool _pendienteReintento = false;
  bool _nubeTieneDatos = false;

  Timer? _timerPushLocal;
  Timer? _timerPullRemoto;
  Timer? _debouncePush;
  Timer? _debounceRealtime;
  Timer? _timerHeartbeatWs;
  WebSocket? _ws;
  int _wsRef = 1;

  /// Inicializa los timers de sincronización y el canal Realtime de Supabase.
  Future<void> inicializar() async {
    if (_inicializado) return;
    _inicializado = true;

    // 1. Primera sincronización completa (Pull + Push)
    unawaited(sincronizarAhora(forzarPull: true));

    // 2. Conectar WebSocket de Supabase Realtime para cambios instantáneos
    unawaited(_conectarRealtimeWebSocket());

    // 3. Revisión rápida local cada 2 segundos por si hubo escrituras locales
    _timerPushLocal?.cancel();
    _timerPushLocal = Timer.periodic(const Duration(seconds: 2), (_) {
      _verificarCambiosLocalesPendientes();
    });

    // 4. Sincronización periódica completa cada 25 segundos (respaldo multi-dispositivo;
    //    los cambios inmediatos llegan en vivo vía WebSocket Realtime)
    _timerPullRemoto?.cancel();
    _timerPullRemoto = Timer.periodic(const Duration(seconds: 25), (_) {
      sincronizarAhora(forzarPull: true);
    });
  }

  /// Dispara un push inmediato (con debounce de 200ms) tras un cambio local.
  void notificarCambioLocal() {
    _debouncePush?.cancel();
    _debouncePush = Timer(const Duration(milliseconds: 200), () {
      sincronizarAhora(forzarPull: false);
    });
  }

  /// Instala las tablas auxiliares y triggers en SQLite para capturar
  /// automáticamente cualquier UPDATE o DELETE en las 19 tablas.
  Future<void> instalarTriggersSQLite(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS _sync_control (
        id INTEGER PRIMARY KEY,
        aplicando_remoto INTEGER NOT NULL DEFAULT 0
      )
    ''');
    await db.insert(
      '_sync_control',
      {'id': 1, 'aplicando_remoto': 0},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS _sync_eliminados (
        id_cola    INTEGER PRIMARY KEY AUTOINCREMENT,
        tabla      TEXT NOT NULL,
        pk_col     TEXT NOT NULL,
        pk_val     TEXT NOT NULL,
        pk_col2    TEXT,
        pk_val2    TEXT,
        created_at TEXT NOT NULL
      )
    ''');

    for (final tabla in _tablasOrdenadas) {
      final pk = _pkTabla[tabla]!;
      if (tabla == 'conductor_automovil') {
        await db.execute('''
          CREATE TRIGGER IF NOT EXISTS trg_sync_del_conductor_automovil
          AFTER DELETE ON conductor_automovil
          WHEN (SELECT aplicando_remoto FROM _sync_control WHERE id = 1) = 0
          BEGIN
            INSERT INTO _sync_eliminados (tabla, pk_col, pk_val, pk_col2, pk_val2, created_at)
            VALUES ('conductor_automovil', 'id_conductor', OLD.id_conductor, 'id_auto', OLD.id_auto, datetime('now'));
          END;
        ''');
        await db.execute('''
          CREATE TRIGGER IF NOT EXISTS trg_sync_upd_conductor_automovil
          AFTER UPDATE ON conductor_automovil
          WHEN (SELECT aplicando_remoto FROM _sync_control WHERE id = 1) = 0
               AND NEW.sincronizado = 1 AND OLD.sincronizado = 1
          BEGIN
            UPDATE conductor_automovil
            SET sincronizado = 0
            WHERE id_conductor = NEW.id_conductor AND id_auto = NEW.id_auto;
          END;
        ''');
      } else {
        await db.execute('''
          CREATE TRIGGER IF NOT EXISTS trg_sync_del_$tabla
          AFTER DELETE ON $tabla
          WHEN (SELECT aplicando_remoto FROM _sync_control WHERE id = 1) = 0
          BEGIN
            INSERT INTO _sync_eliminados (tabla, pk_col, pk_val, created_at)
            VALUES ('$tabla', '$pk', OLD.$pk, datetime('now'));
          END;
        ''');
        await db.execute('''
          CREATE TRIGGER IF NOT EXISTS trg_sync_upd_$tabla
          AFTER UPDATE ON $tabla
          WHEN (SELECT aplicando_remoto FROM _sync_control WHERE id = 1) = 0
               AND NEW.sincronizado = 1 AND OLD.sincronizado = 1
          BEGIN
            UPDATE $tabla
            SET sincronizado = 0
            WHERE $pk = NEW.$pk;
          END;
        ''');
      }
    }
  }

  Future<void> _setAplicandoRemoto(DatabaseExecutor db, bool activo) async {
    await db.rawUpdate(
      'UPDATE _sync_control SET aplicando_remoto = ? WHERE id = 1',
      [activo ? 1 : 0],
    );
  }

  /// Verifica rápidamente en SQLite si hay filas con `sincronizado = 0` o eliminaciones.
  Future<void> _verificarCambiosLocalesPendientes() async {
    if (_sincronizando) return;
    try {
      final db = await DatabaseHelper.instance.database;
      final delCount = Sqflite.firstIntValue(
            await db.rawQuery('SELECT COUNT(*) FROM _sync_eliminados'),
          ) ??
          0;
      if (delCount > 0) {
        unawaited(sincronizarAhora(forzarPull: false));
        return;
      }
      for (final tabla in _tablasOrdenadas) {
        final c = Sqflite.firstIntValue(
              await db.rawQuery(
                'SELECT COUNT(*) FROM $tabla WHERE sincronizado = 0 LIMIT 1',
              ),
            ) ??
            0;
        if (c > 0) {
          unawaited(sincronizarAhora(forzarPull: false));
          return;
        }
      }
    } catch (_) {}
  }

  /// Búsqueda rápida y puntual en Supabase solo para el login (1 usuario máx.),
  /// evitando descargar las 19 tablas completas (miles de cuotas/pagos) al iniciar sesión.
  /// Devuelve la fila remota de `usuario` si existe en Supabase, o `null` si no existe / no hay red.
  Future<Map<String, dynamic>?> buscarUsuarioRemotoParaLogin({
    required String identificador,
    String? ciNormalizado,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final id = identificador.trim();
    if (id.isEmpty) return null;

    try {
      Map<String, dynamic>? usuarioRemoto;
      Map<String, dynamic>? conductorRemoto;

      if (id.contains('@')) {
        final correo = id.toLowerCase();
        final enc = Uri.encodeQueryComponent(correo);
        final rows = await _httpGetList(
          '/rest/v1/usuario?select=*&gmail=ilike.$enc&limit=5',
          timeout: timeout,
        );
        if (rows != null) {
          for (final r in rows) {
            if (r['gmail']?.toString().trim().toLowerCase() == correo) {
              usuarioRemoto = r;
              break;
            }
          }
        }
      } else {
        final encCi = Uri.encodeQueryComponent(id);
        final ciNorm = (ciNormalizado ?? id).trim();
        final encNorm = Uri.encodeQueryComponent(ciNorm);
        final condRows = await _httpGetList(
          '/rest/v1/conductor?select=*&or=(ci.eq.$encCi,ci_normalizado.eq.$encNorm)&limit=1',
          timeout: timeout,
        );
        if (condRows != null && condRows.isNotEmpty) {
          conductorRemoto = condRows.first;
          final idUsuario = conductorRemoto['id_usuario']?.toString() ?? '';
          if (idUsuario.isNotEmpty) {
            final encUid = Uri.encodeQueryComponent(idUsuario);
            final usuRows = await _httpGetList(
              '/rest/v1/usuario?select=*&id_usuario=eq.$encUid&limit=1',
              timeout: timeout,
            );
            if (usuRows != null && usuRows.isNotEmpty) {
              usuarioRemoto = usuRows.first;
            }
          }
        }
      }

      // Guardar localmente el usuario (y conductor) recién encontrado si no hay sync activa
      if (usuarioRemoto != null && !_sincronizando) {
        try {
          final db = await DatabaseHelper.instance.database;
          await db.execute('PRAGMA foreign_keys = OFF');
          await _setAplicandoRemoto(db, true);
          try {
            await _reconciliarIdsNaturales(db, 'usuario', [usuarioRemoto]);
            final datosUsu = Map<String, dynamic>.from(usuarioRemoto);
            datosUsu['sincronizado'] = 1;
            await db.insert(
              'usuario',
              datosUsu,
              conflictAlgorithm: ConflictAlgorithm.replace,
            );

            if (conductorRemoto != null) {
              await _reconciliarIdsNaturales(db, 'conductor', [conductorRemoto]);
              final datosCond = Map<String, dynamic>.from(conductorRemoto);
              datosCond['sincronizado'] = 1;
              await db.insert(
                'conductor',
                datosCond,
                conflictAlgorithm: ConflictAlgorithm.replace,
              );
            }
          } finally {
            await _setAplicandoRemoto(db, false);
            await db.execute('PRAGMA foreign_keys = ON');
          }
        } catch (_) {}
      }

      return usuarioRemoto;
    } catch (_) {
      return null;
    }
  }

  /// Ejecuta el ciclo de sincronización con Supabase:
  /// 1. Envía eliminaciones pendientes (`_sync_eliminados`).
  /// 2. Si [forzarPull] es true (o la nube aún no fue consultada), descarga cambios
  ///    remotos de Supabase, reconciliando IDs naturales y aplicando altas/bajas/cambios.
  /// 3. Sube todos los registros locales con `sincronizado = 0`.
  Future<bool> sincronizarAhora({bool forzarPull = true}) async {
    if (_sincronizando) {
      _pendienteReintento = true;
      return false;
    }
    _sincronizando = true;
    int cambiosAplicadosLocalmente = 0;

    try {
      final db = await DatabaseHelper.instance.database;

      // PASO 1: Procesar cola de eliminaciones locales hacia Supabase
      await _empujarEliminacionesPendientes(db);

      // PASO 2: Pull desde Supabase (en orden Padre -> Hijo)
      if (forzarPull || !_nubeTieneDatos) {
        cambiosAplicadosLocalmente += await _descargarDesdeSupabase(db);
      }

      // PASO 3: Push de registros locales pendientes (sincronizado = 0)
      await _subirCambiosLocales(db);

      // Si durante el push la nube estaba vacía y recién se pobló, marcar _nubeTieneDatos
      _nubeTieneDatos = true;
    } catch (e) {
      debugPrint('[SupabaseSync] Error de sincronización: $e');
    } finally {
      _sincronizando = false;
      if (cambiosAplicadosLocalmente > 0) {
        cambiosRemotosNotifier.value++;
      }
      if (_pendienteReintento) {
        _pendienteReintento = false;
        Timer(const Duration(milliseconds: 300), () {
          sincronizarAhora(forzarPull: false);
        });
      }
    }
    return cambiosAplicadosLocalmente > 0;
  }

  // ===========================================================================
  // PASO 1: EMPUJAR ELIMINACIONES LOCALES A SUPABASE (EN LOTES `in.(...)`)
  // ===========================================================================
  Future<void> _empujarEliminacionesPendientes(Database db) async {
    final eliminados = await db.query(
      '_sync_eliminados',
      orderBy: 'id_cola ASC',
    );
    if (eliminados.isEmpty) return;

    const batchSize = 100;
    int i = 0;

    while (i < eliminados.length) {
      final row = eliminados[i];
      final idCola = row['id_cola'] as int;
      final tabla = row['tabla']?.toString() ?? '';
      final pkCol = row['pk_col']?.toString() ?? '';
      final pkVal = row['pk_val']?.toString() ?? '';
      final pkCol2 = row['pk_col2']?.toString();
      final pkVal2 = row['pk_val2']?.toString();

      if (tabla.isEmpty || pkCol.isEmpty || pkVal.isEmpty) {
        await db.delete(
          '_sync_eliminados',
          where: 'id_cola = ?',
          whereArgs: [idCola],
        );
        i++;
        continue;
      }

      // Llave compuesta (ej. conductor_automovil): eliminación individual
      if (pkCol2 != null && pkCol2.isNotEmpty && pkVal2 != null) {
        final query =
            '$pkCol=eq.${Uri.encodeQueryComponent(pkVal)}&$pkCol2=eq.${Uri.encodeQueryComponent(pkVal2)}';
        final ok = await _httpDelete('/rest/v1/$tabla?$query');
        if (ok) {
          await db.delete(
            '_sync_eliminados',
            where: 'id_cola = ?',
            whereArgs: [idCola],
          );
          i++;
        } else {
          break;
        }
        continue;
      }

      // Agrupar filas consecutivas de la misma tabla y PK simple (respeta el orden FIFO / FKs)
      final idsCola = <int>[idCola];
      final valoresPk = <String>[pkVal];
      int j = i + 1;
      while (j < eliminados.length && idsCola.length < batchSize) {
        final sig = eliminados[j];
        final sigTabla = sig['tabla']?.toString() ?? '';
        final sigPkCol = sig['pk_col']?.toString() ?? '';
        final sigPkVal = sig['pk_val']?.toString() ?? '';
        final sigPkCol2 = sig['pk_col2']?.toString();
        if (sigTabla == tabla &&
            sigPkCol == pkCol &&
            sigPkVal.isNotEmpty &&
            (sigPkCol2 == null || sigPkCol2.isEmpty)) {
          idsCola.add(sig['id_cola'] as int);
          valoresPk.add(sigPkVal);
          j++;
        } else {
          break;
        }
      }

      final String query;
      if (valoresPk.length == 1) {
        query = '$pkCol=eq.${Uri.encodeQueryComponent(valoresPk.first)}';
      } else {
        final lista = valoresPk
            .map((v) => '"${v.replaceAll('"', '')}"')
            .join(',');
        query = '$pkCol=in.(${Uri.encodeQueryComponent(lista)})';
      }

      final ok = await _httpDelete('/rest/v1/$tabla?$query');
      if (ok) {
        final placeholders = List.filled(idsCola.length, '?').join(',');
        await db.delete(
          '_sync_eliminados',
          where: 'id_cola IN ($placeholders)',
          whereArgs: idsCola,
        );
        i = j;
      } else {
        // Si no hay red, detenemos la cola para reintentar en el siguiente ciclo
        break;
      }
    }
  }

  // ===========================================================================
  // PASO 2: DESCARGAR CAMBIOS REMOTOS DESDE SUPABASE (PULL + RECONCILIACIÓN)
  // ===========================================================================
  Future<int> _descargarDesdeSupabase(Database db) async {
    int totalCambios = 0;

    // Obtener claves que están pendientes de eliminación local para no re-insertarlas
    final elimRows = await db.query('_sync_eliminados');
    final pendientesEliminar = <String>{
      for (final r in elimRows)
        '${r['tabla']}:${r['pk_val']}:${r['pk_val2'] ?? ''}',
    };

    // Descargar todas las tablas en paralelo con paginación automática (>1000 filas)
    final Map<String, List<Map<String, dynamic>>> remotosPorTabla = {};
    final resultados = await Future.wait(
      _tablasOrdenadas.map((t) async {
        final lista = await _httpGetAllRows(t);
        return MapEntry(t, lista);
      }),
    );

    for (final entry in resultados) {
      if (entry.value == null) {
        // Si falló la red en alguna consulta, abortamos el pull sin tocar SQLite
        return 0;
      }
      remotosPorTabla[entry.key] = entry.value!;
    }

    final nubeYaInicializada =
        (remotosPorTabla['usuario']?.isNotEmpty ?? false) ||
        (remotosPorTabla['conductor']?.isNotEmpty ?? false);
    if (nubeYaInicializada) {
      _nubeTieneDatos = true;
    }

    await db.execute('PRAGMA foreign_keys = OFF');
    await _setAplicandoRemoto(db, true);
    try {
      // 1. Reconciliar primero IDs naturales de catálogos base
      for (final tabla in _tablasOrdenadas) {
        final remotos = remotosPorTabla[tabla] ?? const [];
        if (remotos.isNotEmpty) {
          totalCambios += await _reconciliarIdsNaturales(db, tabla, remotos);
        }
      }

      // 2. Aplicar todas las inserciones, actualizaciones y bajas dentro de
      // una sola transacción atómica en lote (batch) de SQLite para máxima
      // fluidez incluso con miles de cuotas y pagos.
      await db.execute('PRAGMA foreign_keys = OFF');
      await db.transaction((txn) async {
        for (final tabla in _tablasOrdenadas) {
          final remotos = remotosPorTabla[tabla] ?? const [];
          if (remotos.isEmpty && !nubeYaInicializada) continue;

          final localesList = await txn.query(tabla);
          final pk = _pkTabla[tabla]!;
          final esCompuesta = tabla == 'conductor_automovil';

          String keyDe(Map<String, dynamic> fila) {
            if (esCompuesta) {
              return '${fila['id_conductor']}:${fila['id_auto']}';
            }
            return fila[pk]?.toString() ?? '';
          }

          final localesMap = <String, Map<String, dynamic>>{
            for (final l in localesList) keyDe(l): l,
          };
          final remotosKeys = <String>{};
          final batch = txn.batch();
          int cambiosTabla = 0;

          for (final r in remotos) {
            final key = keyDe(r);
            if (key.isEmpty) continue;
            remotosKeys.add(key);

            final elimKey = esCompuesta
                ? '$tabla:${r['id_conductor']}:${r['id_auto']}'
                : '$tabla:$key:';
            if (pendientesEliminar.contains(elimKey)) continue;

            final datosRemotos = Map<String, dynamic>.from(r);
            datosRemotos['sincronizado'] = 1;

            final local = localesMap[key];
            if (local == null) {
              batch.insert(
                tabla,
                datosRemotos,
                conflictAlgorithm: ConflictAlgorithm.replace,
              );
              cambiosTabla++;
            } else {
              final localSync = (local['sincronizado'] as num?)?.toInt() ?? 1;
              final localUpd = local['updated_at']?.toString() ?? '';
              final remUpd = datosRemotos['updated_at']?.toString() ?? '';

              bool debeActualizar = false;
              if (localSync == 1) {
                debeActualizar = _filaCambio(local, datosRemotos);
              } else {
                if (localUpd == kSupabaseSeedTimestamp ||
                    remUpd.compareTo(localUpd) > 0) {
                  debeActualizar = true;
                }
              }

              if (debeActualizar) {
                if (esCompuesta) {
                  batch.update(
                    tabla,
                    datosRemotos,
                    where: 'id_conductor = ? AND id_auto = ?',
                    whereArgs: [
                      datosRemotos['id_conductor'],
                      datosRemotos['id_auto'],
                    ],
                  );
                } else {
                  batch.update(
                    tabla,
                    datosRemotos,
                    where: '$pk = ?',
                    whereArgs: [key],
                  );
                }
                cambiosTabla++;
              }
            }
          }

          if (nubeYaInicializada) {
            for (final l in localesList) {
              final key = keyDe(l);
              if (remotosKeys.contains(key)) continue;

              final localSync = (l['sincronizado'] as num?)?.toInt() ?? 0;
              final localUpd = l['updated_at']?.toString() ?? '';
              if (localSync == 1 || localUpd == kSupabaseSeedTimestamp) {
                if (esCompuesta) {
                  batch.delete(
                    tabla,
                    where: 'id_conductor = ? AND id_auto = ?',
                    whereArgs: [l['id_conductor'], l['id_auto']],
                  );
                } else {
                  batch.delete(
                    tabla,
                    where: '$pk = ?',
                    whereArgs: [key],
                  );
                }
                cambiosTabla++;
              }
            }
          }

          if (cambiosTabla > 0) {
            await batch.commit(noResult: true);
            totalCambios += cambiosTabla;
          }
        }
      });
    } finally {
      await _setAplicandoRemoto(db, false);
      await db.execute('PRAGMA foreign_keys = ON');
    }

    return totalCambios;
  }

  bool _filaCambio(Map<String, dynamic> local, Map<String, dynamic> remoto) {
    for (final entry in remoto.entries) {
      final k = entry.key;
      if (k == 'sincronizado') continue;
      final vRem = entry.value;
      final vLoc = local[k];
      if (vRem == null && vLoc == null) continue;
      if (vRem is num && vLoc is num) {
        if ((vRem.toDouble() - vLoc.toDouble()).abs() > 1e-7) return true;
        continue;
      }
      if (vRem?.toString() != vLoc?.toString()) return true;
    }
    return false;
  }

  /// Reconcilia IDs primarios cuando un registro local tiene la misma clave
  /// única natural (`gmail`, `ci`, `placa`, `nombre`, `nro_recibo`) que un
  /// registro remoto en Supabase pero distinto UUID.
  Future<int> _reconciliarIdsNaturales(
    Database db,
    String tabla,
    List<Map<String, dynamic>> remotos,
  ) async {
    int reconciliados = 0;

    if (tabla == 'usuario') {
      for (final r in remotos) {
        final remId = r['id_usuario']?.toString() ?? '';
        final gmail = r['gmail']?.toString().trim().toLowerCase();
        if (remId.isEmpty || gmail == null || gmail.isEmpty) continue;

        final loc = await db.query(
          'usuario',
          where: 'LOWER(gmail) = ? AND id_usuario != ?',
          whereArgs: [gmail, remId],
          limit: 1,
        );
        if (loc.isNotEmpty) {
          final locId = loc.first['id_usuario'].toString();
          await _migrarIdUsuarioLocal(db, locId, remId);
          reconciliados++;
        }
      }
    } else if (tabla == 'conductor') {
      for (final r in remotos) {
        final remCondId = r['id_conductor']?.toString() ?? '';
        final remUsuId = r['id_usuario']?.toString() ?? '';
        final ci = r['ci']?.toString().trim() ?? '';
        final ciNorm = r['ci_normalizado']?.toString().trim() ?? '';
        if (remCondId.isEmpty || ci.isEmpty) continue;

        final loc = await db.query(
          'conductor',
          where: '(ci = ? OR ci_normalizado = ?) AND id_conductor != ?',
          whereArgs: [ci, ciNorm.isEmpty ? ci : ciNorm, remCondId],
          limit: 1,
        );
        if (loc.isNotEmpty) {
          final locCondId = loc.first['id_conductor'].toString();
          final locUsuId = loc.first['id_usuario']?.toString() ?? '';
          if (locUsuId.isNotEmpty &&
              remUsuId.isNotEmpty &&
              locUsuId != remUsuId) {
            await _migrarIdUsuarioLocal(db, locUsuId, remUsuId);
          }
          await _migrarIdConductorLocal(db, locCondId, remCondId);
          reconciliados++;
        }
      }
    } else if (tabla == 'automovil') {
      for (final r in remotos) {
        final remAutoId = r['id_auto']?.toString() ?? '';
        final placa = r['placa']?.toString().trim() ?? '';
        final placaNorm = r['placa_normalizada']?.toString().trim() ?? '';
        if (remAutoId.isEmpty || placa.isEmpty) continue;

        final loc = await db.query(
          'automovil',
          where: '(placa = ? OR placa_normalizada = ?) AND id_auto != ?',
          whereArgs: [placa, placaNorm.isEmpty ? placa : placaNorm, remAutoId],
          limit: 1,
        );
        if (loc.isNotEmpty) {
          final locAutoId = loc.first['id_auto'].toString();
          await db.execute('PRAGMA foreign_keys = OFF');
          try {
            await db.rawUpdate(
              'UPDATE automovil SET id_auto = ? WHERE id_auto = ?',
              [remAutoId, locAutoId],
            );
            await db.rawUpdate(
              'UPDATE conductor_automovil SET id_auto = ? WHERE id_auto = ?',
              [remAutoId, locAutoId],
            );
          } finally {
            await db.execute('PRAGMA foreign_keys = ON');
          }
          reconciliados++;
        }
      }
    } else if (tabla == 'punto_de_control') {
      for (final r in remotos) {
        final remPuntoId = r['id_punto']?.toString() ?? '';
        final nombre = r['nombre']?.toString().trim().toLowerCase() ?? '';
        final orden = (r['orden'] as num?)?.toInt();
        if (remPuntoId.isEmpty) continue;

        final loc = await db.query(
          'punto_de_control',
          where: '(LOWER(nombre) = ? OR (orden IS NOT NULL AND orden = ?)) AND id_punto != ?',
          whereArgs: [nombre, orden ?? -999, remPuntoId],
          limit: 1,
        );
        if (loc.isNotEmpty) {
          final locPuntoId = loc.first['id_punto'].toString();
          await db.execute('PRAGMA foreign_keys = OFF');
          try {
            await db.rawUpdate(
              'UPDATE punto_de_control SET id_punto = ? WHERE id_punto = ?',
              [remPuntoId, locPuntoId],
            );
            await db.rawUpdate(
              'UPDATE asistencia SET id_punto = ? WHERE id_punto = ?',
              [remPuntoId, locPuntoId],
            );
          } finally {
            await db.execute('PRAGMA foreign_keys = ON');
          }
          reconciliados++;
        }
      }
    } else if (tabla == 'tipo_cuota') {
      for (final r in remotos) {
        final remTipoId = r['id_tipo_cuota']?.toString() ?? '';
        final nombre = r['nombre']?.toString().trim().toLowerCase() ?? '';
        if (remTipoId.isEmpty || nombre.isEmpty) continue;

        final loc = await db.query(
          'tipo_cuota',
          where: 'LOWER(nombre) = ? AND id_tipo_cuota != ?',
          whereArgs: [nombre, remTipoId],
          limit: 1,
        );
        if (loc.isNotEmpty) {
          final locTipoId = loc.first['id_tipo_cuota'].toString();
          await db.execute('PRAGMA foreign_keys = OFF');
          try {
            await db.rawUpdate(
              'UPDATE tipo_cuota SET id_tipo_cuota = ? WHERE id_tipo_cuota = ?',
              [remTipoId, locTipoId],
            );
            await db.rawUpdate(
              'UPDATE cuota SET id_tipo_cuota = ? WHERE id_tipo_cuota = ?',
              [remTipoId, locTipoId],
            );
            await db.rawUpdate(
              'UPDATE pasanaco SET id_tipo_cuota = ? WHERE id_tipo_cuota = ?',
              [remTipoId, locTipoId],
            );
          } finally {
            await db.execute('PRAGMA foreign_keys = ON');
          }
          reconciliados++;
        }
      }
    } else if (tabla == 'reunion') {
      for (final r in remotos) {
        final remReuId = r['id_reunion']?.toString() ?? '';
        final tema = r['tema']?.toString().trim().toLowerCase() ?? '';
        if (remReuId.isEmpty || tema.isEmpty) continue;

        final loc = await db.query(
          'reunion',
          where: 'LOWER(tema) = ? AND id_reunion != ?',
          whereArgs: [tema, remReuId],
          limit: 1,
        );
        if (loc.isNotEmpty) {
          final locReuId = loc.first['id_reunion'].toString();
          await db.execute('PRAGMA foreign_keys = OFF');
          try {
            await db.rawUpdate(
              'UPDATE reunion SET id_reunion = ? WHERE id_reunion = ?',
              [remReuId, locReuId],
            );
            await db.rawUpdate(
              'UPDATE asistencia_reunion SET id_reunion = ? WHERE id_reunion = ?',
              [remReuId, locReuId],
            );
            await db.rawUpdate(
              'UPDATE cuota SET id_reunion = ? WHERE id_reunion = ?',
              [remReuId, locReuId],
            );
          } finally {
            await db.execute('PRAGMA foreign_keys = ON');
          }
          reconciliados++;
        }
      }
    } else if (tabla == 'asistencia_reunion') {
      for (final r in remotos) {
        final remId = r['id_asistencia_reunion']?.toString() ?? '';
        final idReu = r['id_reunion']?.toString() ?? '';
        final idCond = r['id_conductor']?.toString() ?? '';
        if (remId.isEmpty || idReu.isEmpty || idCond.isEmpty) continue;

        final loc = await db.query(
          'asistencia_reunion',
          where:
              'id_reunion = ? AND id_conductor = ? AND id_asistencia_reunion != ?',
          whereArgs: [idReu, idCond, remId],
          limit: 1,
        );
        if (loc.isNotEmpty) {
          final locId = loc.first['id_asistencia_reunion'].toString();
          await db.rawUpdate(
            'UPDATE asistencia_reunion SET id_asistencia_reunion = ? WHERE id_asistencia_reunion = ?',
            [remId, locId],
          );
          reconciliados++;
        }
      }
    } else if (tabla == 'pago') {
      final locRows = await db.query(
        'pago',
        columns: ['id_pago', 'nro_recibo'],
      );
      if (locRows.isNotEmpty) {
        final porRecibo = <String, String>{};
        for (final row in locRows) {
          final nro = row['nro_recibo']?.toString().trim() ?? '';
          final id = row['id_pago']?.toString() ?? '';
          if (nro.isNotEmpty && id.isNotEmpty) {
            porRecibo[nro] = id;
          }
        }
        for (final r in remotos) {
          final remPagoId = r['id_pago']?.toString() ?? '';
          final nroRecibo = r['nro_recibo']?.toString().trim() ?? '';
          if (remPagoId.isEmpty || nroRecibo.isEmpty) continue;

          final locPagoId = porRecibo[nroRecibo];
          if (locPagoId != null && locPagoId != remPagoId) {
            await db.rawUpdate(
              'UPDATE pago SET id_pago = ? WHERE id_pago = ?',
              [remPagoId, locPagoId],
            );
            porRecibo[nroRecibo] = remPagoId;
            reconciliados++;
          }
        }
      }
    }

    return reconciliados;
  }

  Future<void> _migrarIdUsuarioLocal(
    Database db,
    String oldId,
    String newId,
  ) async {
    if (oldId == newId) return;
    await db.execute('PRAGMA foreign_keys = OFF');
    try {
      // Si ya existe una fila con newId, eliminamos la antigua y reasignamos FKs
      final yaExiste = await db.query(
        'usuario',
        where: 'id_usuario = ?',
        whereArgs: [newId],
        limit: 1,
      );
      if (yaExiste.isNotEmpty) {
        await db.delete('usuario', where: 'id_usuario = ?', whereArgs: [oldId]);
      } else {
        await db.rawUpdate(
          'UPDATE usuario SET id_usuario = ? WHERE id_usuario = ?',
          [newId, oldId],
        );
      }
      await db.rawUpdate(
        'UPDATE conductor SET id_usuario = ? WHERE id_usuario = ?',
        [newId, oldId],
      );
      await db.rawUpdate(
        'UPDATE pago SET id_usuario = ? WHERE id_usuario = ?',
        [newId, oldId],
      );
      await db.rawUpdate(
        'UPDATE bitacora SET id_usuario = ? WHERE id_usuario = ?',
        [newId, oldId],
      );
    } finally {
      await db.execute('PRAGMA foreign_keys = ON');
    }

    await SesionService.instance.actualizarIdsReconciliados(
      oldIdUsuario: oldId,
      newIdUsuario: newId,
    );
  }

  Future<void> _migrarIdConductorLocal(
    Database db,
    String oldId,
    String newId,
  ) async {
    if (oldId == newId) return;
    await db.execute('PRAGMA foreign_keys = OFF');
    try {
      final yaExiste = await db.query(
        'conductor',
        where: 'id_conductor = ?',
        whereArgs: [newId],
        limit: 1,
      );
      if (yaExiste.isNotEmpty) {
        await db.delete(
          'conductor',
          where: 'id_conductor = ?',
          whereArgs: [oldId],
        );
      } else {
        await db.rawUpdate(
          'UPDATE conductor SET id_conductor = ? WHERE id_conductor = ?',
          [newId, oldId],
        );
      }
      for (final t in [
        'conductor_automovil',
        'asistencia',
        'sancion',
        'vueltas',
        'cuota',
        'asistencia_reunion',
        'participante_pasanaco',
      ]) {
        await db.rawUpdate(
          'UPDATE $t SET id_conductor = ? WHERE id_conductor = ?',
          [newId, oldId],
        );
      }
      await db.rawUpdate(
        'UPDATE ronda_pasanaco SET id_conductor_beneficiario = ? WHERE id_conductor_beneficiario = ?',
        [newId, oldId],
      );
    } finally {
      await db.execute('PRAGMA foreign_keys = ON');
    }

    await SesionService.instance.actualizarIdsReconciliados(
      oldIdConductor: oldId,
      newIdConductor: newId,
    );
  }

  // ===========================================================================
  // PASO 3: SUBIR CAMBIOS LOCALES A SUPABASE (PUSH UPSERT)
  // ===========================================================================
  Future<void> _subirCambiosLocales(Database db) async {
    for (final tabla in _tablasOrdenadas) {
      final pendientes = await db.query(
        tabla,
        where: 'sincronizado = 0',
      );
      if (pendientes.isEmpty) continue;

      final pk = _pkTabla[tabla]!;
      const chunkSize = 500;

      for (int offset = 0; offset < pendientes.length; offset += chunkSize) {
        final end = (offset + chunkSize < pendientes.length)
            ? offset + chunkSize
            : pendientes.length;
        final subPendientes = pendientes.sublist(offset, end);
        final payload = subPendientes.map((fila) {
          final copia = Map<String, dynamic>.from(fila);
          copia['sincronizado'] = 1;
          return copia;
        }).toList();

        final ok = await _httpUpsert(
          '/rest/v1/$tabla?on_conflict=$pk',
          payload,
        );

        if (ok) {
          await _setAplicandoRemoto(db, true);
          try {
            final batch = db.batch();
            for (final fila in subPendientes) {
              if (tabla == 'conductor_automovil') {
                batch.update(
                  tabla,
                  {'sincronizado': 1},
                  where: 'id_conductor = ? AND id_auto = ?',
                  whereArgs: [fila['id_conductor'], fila['id_auto']],
                );
              } else {
                batch.update(
                  tabla,
                  {'sincronizado': 1},
                  where: '$pk = ?',
                  whereArgs: [fila[pk]],
                );
              }
            }
            await batch.commit(noResult: true);
          } finally {
            await _setAplicandoRemoto(db, false);
          }
        } else if (payload.length > 1) {
          // Fallback fila por fila si alguna fila individual tuvo conflicto
          for (int i = 0; i < payload.length; i++) {
            final item = payload[i];
            final orig = subPendientes[i];
            final okItem = await _httpUpsert(
              '/rest/v1/$tabla?on_conflict=$pk',
              [item],
            );
            if (okItem) {
              await _setAplicandoRemoto(db, true);
              try {
                if (tabla == 'conductor_automovil') {
                  await db.update(
                    tabla,
                    {'sincronizado': 1},
                    where: 'id_conductor = ? AND id_auto = ?',
                    whereArgs: [orig['id_conductor'], orig['id_auto']],
                  );
                } else {
                  await db.update(
                    tabla,
                    {'sincronizado': 1},
                    where: '$pk = ?',
                    whereArgs: [orig[pk]],
                  );
                }
              } finally {
                await _setAplicandoRemoto(db, false);
              }
            }
          }
        }
      }
    }
  }

  // ===========================================================================
  // SUPABASE REALTIME WEBSOCKET (CAMBIOS EN VIVO ENTRE CELULARES)
  // ===========================================================================
  Future<void> _conectarRealtimeWebSocket() async {
    try {
      _ws?.close();
    } catch (_) {}
    _ws = null;

    final wsUrl =
        '${supabaseUrl.replaceFirst('https://', 'wss://')}/realtime/v1/websocket?apikey=$supabaseAnonKey&vsn=1.0.0';
    try {
      final socket = await WebSocket.connect(wsUrl).timeout(
        const Duration(seconds: 8),
      );
      _ws = socket;

      // Unirse al canal public de postgres_changes para todas las tablas
      final joinMsg = jsonEncode({
        'topic': 'realtime:public',
        'event': 'phx_join',
        'payload': {
          'config': {
            'broadcast': {'self': false},
            'presence': {'key': ''},
            'postgres_changes': [
              {'event': '*', 'schema': 'public'},
            ],
          },
        },
        'ref': '${_wsRef++}',
      });
      socket.add(joinMsg);

      // Heartbeat Phoenix cada 25 segundos
      _timerHeartbeatWs?.cancel();
      _timerHeartbeatWs = Timer.periodic(const Duration(seconds: 25), (_) {
        try {
          _ws?.add(
            jsonEncode({
              'topic': 'phoenix',
              'event': 'heartbeat',
              'payload': {},
              'ref': '${_wsRef++}',
            }),
          );
        } catch (_) {}
      });

      socket.listen(
        (dynamic data) {
          if (data is String && data.contains('postgres_changes')) {
            // Esperar 850ms para agrupar ráfagas multi-tabla (ej. tipo_cuota + cuota)
            // en una sola descarga completa y atómica sin fragmentar la pantalla.
            _debounceRealtime?.cancel();
            _debounceRealtime = Timer(const Duration(milliseconds: 850), () {
              sincronizarAhora(forzarPull: true);
            });
          }
        },
        onDone: _programarReconexionWs,
        onError: (_) => _programarReconexionWs(),
        cancelOnError: true,
      );
    } catch (_) {
      _programarReconexionWs();
    }
  }

  void _programarReconexionWs() {
    _timerHeartbeatWs?.cancel();
    Timer(const Duration(seconds: 10), () {
      if (_inicializado) {
        _conectarRealtimeWebSocket();
      }
    });
  }

  // ===========================================================================
  // CLIENTE HTTP NATIVO (PostgREST)
  // ===========================================================================
  void _agregarHeaders(HttpClientRequest req, {String? prefer}) {
    req.headers.set('apikey', supabaseAnonKey);
    req.headers.set('Authorization', 'Bearer $supabaseAnonKey');
    req.headers.set('Content-Type', 'application/json; charset=utf-8');
    req.headers.set('Accept', 'application/json');
    if (prefer != null) {
      req.headers.set('Prefer', prefer);
    }
  }

  /// Descarga todas las filas de [tabla] paginando en bloques de 1000
  /// para superar el límite por defecto de PostgREST sin truncar datos.
  Future<List<Map<String, dynamic>>?> _httpGetAllRows(String tabla) async {
    const pageSize = 1000;
    final pk = _pkTabla[tabla]!;
    final orderClause = pk.split(',').map((c) => '${c.trim()}.asc').join(',');
    final acumulado = <Map<String, dynamic>>[];
    int offset = 0;

    while (true) {
      final pagina = await _httpGetList(
        '/rest/v1/$tabla?select=*&order=$orderClause&limit=$pageSize&offset=$offset',
      );
      if (pagina == null) {
        return null;
      }
      acumulado.addAll(pagina);
      if (pagina.length < pageSize) {
        break;
      }
      offset += pageSize;
    }
    return acumulado;
  }

  Future<List<Map<String, dynamic>>?> _httpGetList(
    String pathAndQuery, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    try {
      final uri = Uri.parse('$supabaseUrl$pathAndQuery');
      final connectTimeout =
          timeout < const Duration(seconds: 12) ? timeout : const Duration(seconds: 12);
      final req = await _http.getUrl(uri).timeout(connectTimeout);
      _agregarHeaders(req);
      final resp = await req.close().timeout(timeout);
      final body = await resp.transform(utf8.decoder).join().timeout(timeout);
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(body);
        if (decoded is List) {
          return decoded
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      }
    } catch (_) {}
    return null;
  }

  Future<bool> _httpUpsert(
    String pathAndQuery,
    List<Map<String, dynamic>> rows,
  ) async {
    try {
      final uri = Uri.parse('$supabaseUrl$pathAndQuery');
      final req = await _http.postUrl(uri).timeout(const Duration(seconds: 12));
      _agregarHeaders(
        req,
        prefer: 'resolution=merge-duplicates,return=minimal',
      );
      final bytes = utf8.encode(jsonEncode(rows));
      req.contentLength = bytes.length;
      req.add(bytes);
      final resp = await req.close().timeout(const Duration(seconds: 20));
      await resp.drain<void>();
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _httpDelete(String pathAndQuery) async {
    try {
      final uri = Uri.parse('$supabaseUrl$pathAndQuery');
      final req =
          await _http.deleteUrl(uri).timeout(const Duration(seconds: 12));
      _agregarHeaders(req, prefer: 'return=minimal');
      final resp = await req.close().timeout(const Duration(seconds: 15));
      await resp.drain<void>();
      return resp.statusCode >= 200 && resp.statusCode < 300;
    } catch (_) {
      return false;
    }
  }
}
