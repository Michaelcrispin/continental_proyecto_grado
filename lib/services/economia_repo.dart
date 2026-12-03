import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import 'database_helper.dart';
import 'supabase_sync_service.dart';

/// Repositorio especializado para la gestión del Objetivo e) Control Económico.
///
/// Implementa lógica de negocio para:
/// - Cobranzas atómicas con cálculo automático de saldos y estados.
/// - Generación correlativa sin saltos de números de recibo (REC-YYYY-NNNNNN).
/// - Estado de cuenta individual para conductores y tesoreros.
/// - Cobro masivo unificado (lotes).
/// - Resumen en tiempo real del Panel de Hacienda y Caja del Día.
class EconomiaRepo {
  EconomiaRepo._internal();
  static final EconomiaRepo instance = EconomiaRepo._internal();

  static const _uuid = Uuid();

  DatabaseHelper get _dh => DatabaseHelper.instance;

  String _nowIso() => DateTime.now().toIso8601String();
  String _hoyFecha() => DateTime.now().toIso8601String().substring(0, 10);

  // ---------------------------------------------------------------------------
  // GESTIÓN DIRECTA DE CUOTAS POR TIPO (FLUJO LIMPIO)
  // ---------------------------------------------------------------------------
  /// Obtiene los conceptos/tipos de cuota disponibles.
  Future<List<Map<String, dynamic>>> listarTiposCuota() async {
    final db = await _dh.database;
    return db.query('tipo_cuota', where: 'activo = 1', orderBy: 'nombre ASC');
  }

  /// Obtiene los tipos de cuota con resumen calculado para las tarjetas UI:
  /// total recaudado, total pendiente, conductores que pagaron y estado ('en_cobro', 'pendiente', 'completada').
  Future<List<Map<String, dynamic>>> listarCuotasConResumen() async {
    final db = await _dh.database;
    final hoy = DateTime.now().toIso8601String().substring(0, 10);
    final sql = '''
      SELECT 
        t.id_tipo_cuota,
        t.nombre,
        t.descripcion,
        COALESCE(t.categoria, 'ayuda') AS categoria,
        t.monto_sugerido,
        t.activo,
        t.es_fijo,
        t.created_at,
        COUNT(DISTINCT q.id_conductor) AS total_conductores,
        COUNT(q.id_cuota) AS total_asignados,
        COALESCE(SUM(q.monto), 0.0) AS total_monto,
        COALESCE(SUM(q.monto_pagado), 0.0) AS total_pagado,
        COALESCE(SUM(q.monto - q.monto_pagado), 0.0) AS total_falta,
        (
          COUNT(DISTINCT q.id_conductor) -
          COUNT(DISTINCT CASE
            WHEN (q.monto - q.monto_pagado) > 0.001 THEN q.id_conductor
          END)
        ) AS cant_pagados,
        COUNT(DISTINCT CASE
          WHEN (q.monto - q.monto_pagado) > 0.001 THEN q.id_conductor
        END) AS cant_deben,
        COUNT(DISTINCT CASE
          WHEN LOWER(COALESCE(t.categoria, '')) IN ('canaston', 'pasanaco')
            AND LOWER(COALESCE(q.estado, 'pendiente')) IN ('pendiente', 'parcial')
            AND (q.monto - q.monto_pagado) > 0.001
            AND q.fecha_vencimiento IS NOT NULL
            AND TRIM(q.fecha_vencimiento) != ''
            AND SUBSTR(TRIM(q.fecha_vencimiento), 1, 10) = ?
          THEN q.id_conductor
        END) AS pendientes_cobro_hoy,
        COUNT(DISTINCT CASE
          WHEN LOWER(COALESCE(t.categoria, '')) IN ('canaston', 'pasanaco')
            AND LOWER(COALESCE(q.estado, 'pendiente')) IN ('pendiente', 'parcial')
            AND (q.monto - q.monto_pagado) > 0.001
            AND q.fecha_vencimiento IS NOT NULL
            AND TRIM(q.fecha_vencimiento) != ''
            AND SUBSTR(TRIM(q.fecha_vencimiento), 1, 10) < ?
          THEN q.id_conductor
        END) AS pendientes_atrasados
      FROM tipo_cuota t
      LEFT JOIN cuota q ON q.id_tipo_cuota = t.id_tipo_cuota
      WHERE t.activo = 1
      GROUP BY t.id_tipo_cuota
      ORDER BY (
        CASE
          WHEN pendientes_cobro_hoy > 0 THEN 0
          WHEN pendientes_atrasados > 0 THEN 1
          WHEN LOWER(COALESCE(t.categoria, '')) = 'multa' AND cant_deben > 0 THEN 1
          ELSE 2
        END
      ) ASC, t.created_at DESC, t.nombre ASC
    ''';
    final rows = await db.rawQuery(sql, [hoy, hoy]);
    return rows.map((r) {
      final totalAsignados = (r['total_asignados'] as num?)?.toInt() ?? 0;
      final totalPagado = (r['total_pagado'] as num?)?.toDouble() ?? 0.0;
      final cantDeben = (r['cant_deben'] as num?)?.toInt() ?? 0;
      final cantPagados = (r['cant_pagados'] as num?)?.toInt() ?? 0;
      final pendientesCobroHoy =
          (r['pendientes_cobro_hoy'] as num?)?.toInt() ?? 0;
      final pendientesAtrasados =
          (r['pendientes_atrasados'] as num?)?.toInt() ?? 0;

      String estado;
      if (totalAsignados == 0 || totalPagado <= 0.001) {
        estado = 'pendiente';
      } else if (cantDeben == 0 && cantPagados > 0) {
        estado = 'completada';
      } else {
        estado = 'en_cobro';
      }

      final map = Map<String, dynamic>.from(r);
      map['estado_calculado'] = estado;
      map['cobrar_hoy'] = pendientesCobroHoy > 0;
      map['pendiente_cobro'] =
          pendientesCobroHoy == 0 && pendientesAtrasados > 0;
      return map;
    }).toList();
  }

  /// Crea un nuevo tipo de cuota (ej: "Apoyo económico", motivo: "Gastos médicos", monto: 200) y
  /// genera automáticamente la deuda para todos los conductores activos.
  Future<String> crearNuevoConceptoCuota({
    required String nombre,
    String? descripcion,
    String categoria = 'ayuda',
    required double monto,
    required String idUsuario,
  }) async {
    final db = await _dh.database;
    final idTipo = _uuid.v4();
    final now = _nowIso();
    final fechaHoy = now.substring(0, 10);
    final descTrim = descripcion?.trim();

    return await db.transaction<String>((txn) async {
      await txn.insert('tipo_cuota', {
        'id_tipo_cuota': idTipo,
        'nombre': nombre.trim(),
        'descripcion': (descTrim != null && descTrim.isNotEmpty)
            ? descTrim
            : null,
        'categoria': categoria,
        'monto_sugerido': monto,
        'activo': 1,
        'es_fijo': 0,
        'created_at': now,
        'updated_at': now,
        'sincronizado': 0,
      });

      final conductores = await txn.rawQuery(
        "SELECT id_conductor FROM conductor WHERE LOWER(estado) = 'activo'",
      );

      final batch = txn.batch();
      for (final c in conductores) {
        batch.insert('cuota', {
          'id_cuota': _uuid.v4(),
          'id_conductor': c['id_conductor'],
          'id_tipo_cuota': idTipo,
          'monto': monto,
          'monto_pagado': 0.0,
          'fecha': fechaHoy,
          'estado': 'pendiente',
          'concepto': nombre.trim(),
          'registrado_por': idUsuario,
          'created_at': now,
          'updated_at': now,
          'sincronizado': 0,
        });
      }
      await batch.commit(noResult: true);

      return idTipo;
    });
  }

  /// Retorna la lista de todos los conductores con estado activo, con id, nombre, ci, foto, interno y grupo.
  Future<List<Map<String, dynamic>>> listarConductoresActivos() async {
    final db = await _dh.database;
    return db.rawQuery('''
      SELECT id_conductor, nombre, ci, foto, telefono, numero_interno, grupo
      FROM conductor
      WHERE LOWER(estado) = 'activo'
      ORDER BY numero_interno ASC, nombre ASC
    ''');
  }

  /// Crea la cuota de Canastón y genera el lote de cobros periódicos en base
  /// al cronograma de fechas para cada conductor seleccionado.
  Future<Map<String, dynamic>> crearCanastonConCronograma({
    required String nombre,
    String? descripcion,
    required double importeCuota,
    required String frecuencia,
    required String reglaDia,
    required List<DateTime> fechasCronograma,
    required List<String> idsConductores,
    required String idUsuario,
  }) async {
    final nombreLimpio = nombre.trim();
    if (nombreLimpio.isEmpty) {
      throw Exception('El nombre del canastón no puede estar vacío.');
    }
    if (importeCuota < 1) {
      throw Exception('El importe por cuota debe ser de al menos Bs. 1.00.');
    }
    if (fechasCronograma.isEmpty) {
      throw Exception('El cronograma no contiene fechas de cobro válidas.');
    }
    if (idsConductores.isEmpty) {
      throw Exception('Debe seleccionar al menos un conductor.');
    }

    final db = await _dh.database;
    final idTipo = _uuid.v4();
    final idLote = _uuid.v4();
    final now = _nowIso();
    final fechaHoy = now.substring(0, 10);

    return await db.transaction<Map<String, dynamic>>((txn) async {
      // 1. Validar que no exista otra cuota con el mismo nombre
      final existente = await txn.query(
        'tipo_cuota',
        where: 'LOWER(nombre) = ? AND activo = 1',
        whereArgs: [nombreLimpio.toLowerCase()],
      );
      if (existente.isNotEmpty) {
        throw Exception(
          'Ya existe una cuota activa con el nombre "$nombreLimpio".',
        );
      }

      // 2. Construir detalle informativo descriptivo
      final descFinal = (descripcion != null && descripcion.trim().isNotEmpty)
          ? descripcion.trim()
          : 'Ahorro Navideño · Frecuencia: $frecuencia ($reglaDia) · ${fechasCronograma.length} cuotas fijas de Bs. ${importeCuota.toStringAsFixed(2)}';

      // 3. Insertar tipo_cuota
      await txn.insert('tipo_cuota', {
        'id_tipo_cuota': idTipo,
        'nombre': nombreLimpio,
        'descripcion': descFinal,
        'categoria': 'canaston',
        'monto_sugerido': importeCuota,
        'activo': 1,
        'es_fijo': 0,
        'created_at': now,
        'updated_at': now,
        'sincronizado': 0,
      });

      // 4. Insertar las cuotas calendarizadas por lote para cada chofer
      final batch = txn.batch();
      final totalFechas = fechasCronograma.length;

      for (final idConductor in idsConductores) {
        for (int i = 0; i < totalFechas; i++) {
          final f = fechasCronograma[i];
          final fVencStr =
              '${f.year.toString().padLeft(4, '0')}-${f.month.toString().padLeft(2, '0')}-${f.day.toString().padLeft(2, '0')}';
          final nroCuota = i + 1;

          batch.insert('cuota', {
            'id_cuota': _uuid.v4(),
            'id_conductor': idConductor,
            'id_tipo_cuota': idTipo,
            'monto': importeCuota,
            'monto_pagado': 0.0,
            'fecha': fechaHoy,
            'fecha_vencimiento': fVencStr,
            'concepto': '$nombreLimpio · Cuota $nroCuota de $totalFechas',
            'id_lote': idLote,
            'registrado_por': idUsuario,
            'estado': 'pendiente',
            'created_at': now,
            'updated_at': now,
            'sincronizado': 0,
          });
        }
      }

      await batch.commit(noResult: true);

      return {
        'id_tipo_cuota': idTipo,
        'id_lote': idLote,
        'total_cuotas_generadas': idsConductores.length * totalFechas,
        'total_fechas': totalFechas,
        'total_conductores': idsConductores.length,
        'monto_total_por_conductor': importeCuota * totalFechas,
      };
    });
  }

  /// Crea una cuota de Apoyo Económico (Solidaria) para un conductor beneficiario.
  /// Genera una cuota por cada conductor aportante (excluyendo automáticamente al beneficiario).
  Future<Map<String, dynamic>> crearApoyoEconomico({
    required String nombre,
    required String motivo,
    required String modalidad, // 'obligatoria' | 'voluntaria'
    required String idConductorBeneficiario,
    required String nombreBeneficiario,
    required double importePorChofer,
    DateTime? fechaLimite,
    required List<String> idsAportantes,
    required String idUsuario,
  }) async {
    final nombreLimpio = nombre.trim();
    if (nombreLimpio.isEmpty) {
      throw Exception('El título del apoyo económico no puede estar vacío.');
    }
    if (idConductorBeneficiario.trim().isEmpty) {
      throw Exception('Debe seleccionar al conductor beneficiario.');
    }
    if (importePorChofer < 1) {
      throw Exception(
        'El importe por conductor debe ser de al menos Bs. 1.00.',
      );
    }

    // Filtrar al beneficiario para que no aporte a su propia ayuda
    final aportantesFiltrados = idsAportantes
        .where((id) => id != idConductorBeneficiario)
        .toList();

    if (aportantesFiltrados.isEmpty) {
      throw Exception('Debe haber al menos un conductor aportante.');
    }

    final db = await _dh.database;
    final idTipo = _uuid.v4();
    final idLote = _uuid.v4();
    final now = _nowIso();
    final fechaHoy = now.substring(0, 10);
    final fVencStr = fechaLimite != null
        ? '${fechaLimite.year.toString().padLeft(4, '0')}-${fechaLimite.month.toString().padLeft(2, '0')}-${fechaLimite.day.toString().padLeft(2, '0')}'
        : null;

    final modLabel = modalidad == 'obligatoria' ? 'Obligatoria' : 'Voluntaria';
    final motivoLimpio = motivo.trim().isNotEmpty
        ? motivo.trim()
        : 'Apoyo económico solidario';
    final descFinal =
        'Beneficiario: $nombreBeneficiario | Modalidad: $modLabel | Motivo: $motivoLimpio';

    return await db.transaction<Map<String, dynamic>>((txn) async {
      // 1. Validar que no exista otra cuota activa con el mismo nombre
      final existente = await txn.query(
        'tipo_cuota',
        where: 'LOWER(nombre) = ? AND activo = 1',
        whereArgs: [nombreLimpio.toLowerCase()],
      );
      if (existente.isNotEmpty) {
        throw Exception(
          'Ya existe una cuota activa con el nombre "$nombreLimpio".',
        );
      }

      // 2. Insertar en tipo_cuota
      await txn.insert('tipo_cuota', {
        'id_tipo_cuota': idTipo,
        'nombre': nombreLimpio,
        'descripcion': descFinal,
        'categoria': 'ayuda',
        'monto_sugerido': importePorChofer,
        'activo': 1,
        'es_fijo': modalidad == 'obligatoria' ? 1 : 0,
        'created_at': now,
        'updated_at': now,
        'sincronizado': 0,
      });

      // 3. Insertar cuota para cada chofer aportante
      final batch = txn.batch();
      for (final idConductor in aportantesFiltrados) {
        batch.insert('cuota', {
          'id_cuota': _uuid.v4(),
          'id_conductor': idConductor,
          'id_tipo_cuota': idTipo,
          'monto': importePorChofer,
          'monto_pagado': 0.0,
          'fecha': fechaHoy,
          'fecha_vencimiento': fVencStr,
          'concepto': '$nombreLimpio · Solidaridad con $nombreBeneficiario',
          'id_lote': idLote,
          'registrado_por': idUsuario,
          'estado': 'pendiente',
          'created_at': now,
          'updated_at': now,
          'sincronizado': 0,
        });
      }

      await batch.commit(noResult: true);

      return {
        'id_tipo_cuota': idTipo,
        'id_lote': idLote,
        'total_cuotas_generadas': aportantesFiltrados.length,
        'total_aportantes': aportantesFiltrados.length,
        'monto_total_esperado': importePorChofer * aportantesFiltrados.length,
      };
    });
  }

  /// Actualiza el título, motivo descriptivo, categoría y monto de una cuota existente.
  Future<void> actualizarTipoCuota({
    required String idTipoCuota,
    required String nombre,
    String? descripcion,
    String? categoria,
    required double monto,
  }) async {
    if (monto < 1) {
      throw Exception('El monto por conductor debe ser de al menos Bs. 1.00.');
    }
    final db = await _dh.database;
    final now = _nowIso();
    final descTrim = descripcion?.trim();

    await db.transaction((txn) async {
      final updateData = <String, dynamic>{
        'nombre': nombre.trim(),
        'descripcion': (descTrim != null && descTrim.isNotEmpty)
            ? descTrim
            : null,
        'monto_sugerido': monto,
        'updated_at': now,
      };
      if (categoria != null) {
        updateData['categoria'] = categoria;
      }

      await txn.update(
        'tipo_cuota',
        updateData,
        where: 'id_tipo_cuota = ?',
        whereArgs: [idTipoCuota],
      );

      await txn.rawUpdate(
        '''
        UPDATE cuota 
        SET monto = ?, concepto = ?, updated_at = ?
        WHERE id_tipo_cuota = ? AND monto_pagado = 0
      ''',
        [monto, nombre.trim(), now, idTipoCuota],
      );
    });
  }

  /// Elimina una cuota específica y todos sus registros asociados.
  Future<void> eliminarTipoCuota(String idTipoCuota) async {
    final db = await _dh.database;
    await db.transaction((txn) async {
      final cuotas = await txn.query(
        'cuota',
        where: 'id_tipo_cuota = ?',
        whereArgs: [idTipoCuota],
      );
      for (final q in cuotas) {
        await txn.delete(
          'pago',
          where: 'id_cuota = ?',
          whereArgs: [q['id_cuota']],
        );
      }
      await txn.delete(
        'cuota',
        where: 'id_tipo_cuota = ?',
        whereArgs: [idTipoCuota],
      );
      await txn.delete(
        'tipo_cuota',
        where: 'id_tipo_cuota = ?',
        whereArgs: [idTipoCuota],
      );
    });
  }

  /// Borra absolutamente todas las cuotas, pagos y tipos de cuota creados para iniciar desde cero.
  Future<void> vaciarTodasLasCuotas() async {
    final db = await _dh.database;
    await db.transaction((txn) async {
      await txn.delete('pago');
      await txn.delete('cuota');
      await txn.delete('tipo_cuota');
    });
  }

  /// Retorna la lista de TODOS los conductores activos con su estado financiero para una cuota dada.
  /// Muestra: conductor_nombre, ci, foto, monto_total, monto_pagado (verde) y monto_falta (rojo).
  /// Retorna la lista de conductores asociados a una cuota sin duplicados (1 fila por chofer).
  /// Calcula el total acumulado de cuotas, lo pagado, lo pendiente, el conteo de cuotas
  /// pagadas vs pendientes y la próxima fecha de vencimiento a pagar.
  Future<List<Map<String, dynamic>>> estadoConductoresPorCuota(
    String idTipoCuota,
  ) async {
    final db = await _dh.database;

    final countRes =
        Sqflite.firstIntValue(
          await db.rawQuery(
            'SELECT COUNT(*) FROM cuota WHERE id_tipo_cuota = ?',
            [idTipoCuota],
          ),
        ) ??
        0;

    if (countRes > 0) {
      return await db.rawQuery(
        '''
        SELECT 
          c.id_conductor,
          c.nombre AS conductor_nombre,
          c.ci AS conductor_ci,
          c.foto AS conductor_foto,
          c.telefono AS conductor_telefono,
          t.nombre AS tipo_nombre,
          t.id_tipo_cuota,
          COALESCE(t.categoria, 'ayuda') AS categoria,
          t.monto_sugerido,
          COALESCE(SUM(q.monto), t.monto_sugerido) AS monto_total,
          COALESCE(SUM(q.monto_pagado), 0.0) AS monto_pagado,
          COALESCE(SUM(q.monto - q.monto_pagado), 0.0) AS monto_falta,
          COUNT(q.id_cuota) AS total_cuotas,
          SUM(CASE WHEN q.monto_pagado >= (q.monto - 0.001) AND q.monto > 0 THEN 1 ELSE 0 END) AS cuotas_pagadas,
          SUM(CASE WHEN (q.monto - q.monto_pagado) > 0.001 THEN 1 ELSE 0 END) AS cuotas_pendientes,
          MIN(CASE WHEN (q.monto - q.monto_pagado) > 0.001 THEN q.fecha_vencimiento ELSE NULL END) AS proxima_fecha_pago,
          MIN(CASE WHEN (q.monto - q.monto_pagado) > 0.001 THEN (q.monto - q.monto_pagado) ELSE NULL END) AS proximo_monto_pago,
          (
            SELECT q2.id_cuota 
            FROM cuota q2 
            WHERE q2.id_conductor = c.id_conductor 
              AND q2.id_tipo_cuota = t.id_tipo_cuota 
              AND (q2.monto - q2.monto_pagado) > 0.001
            ORDER BY COALESCE(q2.fecha_vencimiento, q2.fecha) ASC, q2.created_at ASC
            LIMIT 1
          ) AS proxima_id_cuota,
          (
            SELECT p.fecha 
            FROM pago p 
            JOIN cuota q3 ON q3.id_cuota = p.id_cuota 
            WHERE q3.id_conductor = c.id_conductor AND q3.id_tipo_cuota = t.id_tipo_cuota 
            ORDER BY p.fecha DESC, p.created_at DESC 
            LIMIT 1
          ) AS fecha_pago,
          (
            SELECT p.metodo 
            FROM pago p 
            JOIN cuota q3 ON q3.id_cuota = p.id_cuota 
            WHERE q3.id_conductor = c.id_conductor AND q3.id_tipo_cuota = t.id_tipo_cuota 
            ORDER BY p.fecha DESC, p.created_at DESC 
            LIMIT 1
          ) AS metodo_pago
        FROM conductor c
        JOIN cuota q ON q.id_conductor = c.id_conductor AND q.id_tipo_cuota = ?
        JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
        WHERE LOWER(c.estado) = 'activo'
        GROUP BY c.id_conductor
        ORDER BY c.nombre ASC
      ''',
        [idTipoCuota],
      );
    } else {
      return await db.rawQuery(
        '''
        SELECT 
          c.id_conductor,
          c.nombre AS conductor_nombre,
          c.ci AS conductor_ci,
          c.foto AS conductor_foto,
          c.telefono AS conductor_telefono,
          t.nombre AS tipo_nombre,
          t.id_tipo_cuota,
          COALESCE(t.categoria, 'ayuda') AS categoria,
          t.monto_sugerido,
          COALESCE(t.monto_sugerido, 0.0) AS monto_total,
          0.0 AS monto_pagado,
          COALESCE(t.monto_sugerido, 0.0) AS monto_falta,
          0 AS total_cuotas,
          0 AS cuotas_pagadas,
          1 AS cuotas_pendientes,
          NULL AS proxima_fecha_pago,
          t.monto_sugerido AS proximo_monto_pago,
          NULL AS proxima_id_cuota,
          NULL AS fecha_pago,
          NULL AS metodo_pago
        FROM conductor c
        CROSS JOIN tipo_cuota t ON t.id_tipo_cuota = ?
        WHERE LOWER(c.estado) = 'activo'
        ORDER BY c.nombre ASC
      ''',
        [idTipoCuota],
      );
    }
  }

  /// Retorna la lista detallada de cuotas/fechas programadas de un conductor
  /// para un tipo de cuota específico, ordenadas cronológicamente con datos de recibo si fue pagada.
  Future<List<Map<String, dynamic>>> obtenerCronogramaConductor({
    required String idTipoCuota,
    required String idConductor,
  }) async {
    final db = await _dh.database;
    final sql = '''
      SELECT 
        q.id_cuota,
        q.id_conductor,
        q.id_tipo_cuota,
        q.monto,
        COALESCE(q.monto_pagado, 0.0) AS monto_pagado,
        (q.monto - COALESCE(q.monto_pagado, 0.0)) AS monto_falta,
        q.fecha,
        q.fecha_vencimiento,
        q.concepto,
        q.estado,
        (SELECT p.id_pago FROM pago p WHERE p.id_cuota = q.id_cuota ORDER BY p.fecha DESC, p.created_at DESC LIMIT 1) AS id_pago,
        (SELECT p.nro_recibo FROM pago p WHERE p.id_cuota = q.id_cuota ORDER BY p.fecha DESC, p.created_at DESC LIMIT 1) AS nro_recibo,
        (SELECT p.fecha FROM pago p WHERE p.id_cuota = q.id_cuota ORDER BY p.fecha DESC, p.created_at DESC LIMIT 1) AS fecha_pago,
        (SELECT p.metodo FROM pago p WHERE p.id_cuota = q.id_cuota ORDER BY p.fecha DESC, p.created_at DESC LIMIT 1) AS metodo_pago,
        (SELECT p.observacion FROM pago p WHERE p.id_cuota = q.id_cuota ORDER BY p.fecha DESC, p.created_at DESC LIMIT 1) AS pago_observacion
      FROM cuota q
      WHERE q.id_tipo_cuota = ? AND q.id_conductor = ?
      ORDER BY COALESCE(q.fecha_vencimiento, q.fecha) ASC, q.created_at ASC
    ''';
    return await db.rawQuery(sql, [idTipoCuota, idConductor]);
  }

  /// Obtiene todas las cuotas programadas por fecha y conductor para un tipo de cuota
  /// (usado para construir la matriz mensual por fechas del informe PDF de Canastón).
  Future<List<Map<String, dynamic>>> obtenerMatrizCronogramaPorCuota(
    String idTipoCuota,
  ) async {
    final db = await _dh.database;
    return await db.rawQuery(
      '''
      SELECT 
        q.id_cuota,
        q.id_conductor,
        c.nombre AS conductor_nombre,
        COALESCE(q.fecha_vencimiento, q.fecha) AS fecha_programada,
        q.monto,
        COALESCE(q.monto_pagado, 0.0) AS monto_pagado
      FROM cuota q
      JOIN conductor c ON c.id_conductor = q.id_conductor
      WHERE q.id_tipo_cuota = ? AND LOWER(c.estado) = 'activo'
      ORDER BY COALESCE(q.fecha_vencimiento, q.fecha) ASC, c.nombre ASC
    ''',
      [idTipoCuota],
    );
  }

  /// Calcula el desglose acumulado de pagos de una cuota separados por método
  /// (cuánto se pagó en Efectivo, cuánto por QR y la suma total acumulada).
  Future<Map<String, double>> obtenerDesgloseMetodosCuota(
    String idCuota, {
    Transaction? txn,
  }) async {
    final executor = txn ?? await _dh.database;
    final rows = await executor.rawQuery(
      '''
      SELECT LOWER(COALESCE(metodo, 'efectivo')) AS metodo,
             COALESCE(SUM(monto), 0) AS total
      FROM pago
      WHERE id_cuota = ?
      GROUP BY LOWER(COALESCE(metodo, 'efectivo'))
    ''',
      [idCuota],
    );

    double efectivo = 0.0;
    double qr = 0.0;
    for (final r in rows) {
      final m = r['metodo']?.toString().toLowerCase() ?? 'efectivo';
      final t = (r['total'] as num?)?.toDouble() ?? 0.0;
      if (m == 'qr') {
        qr += t;
      } else {
        efectivo += t;
      }
    }
    return {
      'efectivo': efectivo,
      'qr': qr,
      'total_acumulado': efectivo + qr,
    };
  }

  /// Obtiene la información completa de un pago/recibo para previsualización e impresión en PDF,
  /// incluyendo el desglose acumulado de Efectivo y QR si la cuota tuvo pagos mixtos.
  Future<Map<String, dynamic>?> obtenerDatosReciboPorPago({
    String? idPago,
    String? idCuota,
  }) async {
    final db = await _dh.database;
    final whereClause = idPago != null ? 'p.id_pago = ?' : 'p.id_cuota = ?';
    final arg = idPago ?? idCuota;
    if (arg == null) return null;

    final rows = await db.rawQuery(
      '''
      SELECT 
        p.id_pago,
        p.nro_recibo,
        p.fecha,
        p.created_at,
        p.monto AS monto_pagado,
        p.metodo,
        p.observacion,
        q.id_cuota,
        t.nombre AS tipo_nombre,
        COALESCE(q.concepto, t.nombre) AS concepto,
        c.nombre AS conductor_nombre,
        c.ci AS conductor_ci,
        q.monto AS total_cuota,
        (q.monto - q.monto_pagado) AS saldo_restante
      FROM pago p
      JOIN cuota q ON q.id_cuota = p.id_cuota
      JOIN conductor c ON c.id_conductor = q.id_conductor
      JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
      WHERE $whereClause
      ORDER BY p.fecha DESC, p.created_at DESC
      LIMIT 1
    ''',
      [arg],
    );

    if (rows.isEmpty) return null;
    final data = Map<String, dynamic>.from(rows.first);
    final idC = data['id_cuota']?.toString() ?? '';
    if (idC.isNotEmpty) {
      final desglose = await obtenerDesgloseMetodosCuota(idC);
      data['desglose_efectivo'] = desglose['efectivo'] ?? 0.0;
      data['desglose_qr'] = desglose['qr'] ?? 0.0;
      data['total_acumulado_cuota'] = desglose['total_acumulado'] ?? 0.0;
    }
    return data;
  }

  /// Registra el cobro a un conductor distribuyendo el monto en orden cronológico (FIFO)
  /// a las cuotas periódicas pendientes, o a una cuota específica si se proporciona su id.
  Future<Map<String, dynamic>> cobrarAConductor({
    required String idConductor,
    required String idTipoCuota,
    required double montoACobrar,
    String metodo = 'efectivo',
    required String idUsuario,
    String? idCuotaEspecifica,
  }) async {
    if (montoACobrar < 1) {
      throw Exception('El monto a cobrar debe ser de al menos Bs. 1.00.');
    }
    final db = await _dh.database;
    final now = _nowIso();
    final fechaHoy = now.substring(0, 10);

    return await db.transaction<Map<String, dynamic>>((txn) async {
      List<Map<String, dynamic>> cuotasPendientes;
      if (idCuotaEspecifica != null) {
        cuotasPendientes = await txn.rawQuery(
          'SELECT * FROM cuota WHERE id_cuota = ?',
          [idCuotaEspecifica],
        );
      } else {
        cuotasPendientes = await txn.rawQuery(
          '''
          SELECT * FROM cuota 
          WHERE id_conductor = ? AND id_tipo_cuota = ? AND (monto - monto_pagado) > 0.001
          ORDER BY COALESCE(fecha_vencimiento, fecha) ASC, created_at ASC
        ''',
          [idConductor, idTipoCuota],
        );
      }

      if (cuotasPendientes.isEmpty) {
        final cuotasExistentes = await txn.rawQuery(
          'SELECT * FROM cuota WHERE id_conductor = ? AND id_tipo_cuota = ? LIMIT 1',
          [idConductor, idTipoCuota],
        );
        if (cuotasExistentes.isEmpty) {
          final tipo = (await txn.query(
            'tipo_cuota',
            where: 'id_tipo_cuota = ?',
            whereArgs: [idTipoCuota],
          )).first;
          final totalDeuda = (tipo['monto_sugerido'] as num).toDouble();
          final idCuotaNueva = _uuid.v4();
          await txn.insert('cuota', {
            'id_cuota': idCuotaNueva,
            'id_conductor': idConductor,
            'id_tipo_cuota': idTipoCuota,
            'monto': totalDeuda,
            'monto_pagado': 0.0,
            'fecha': fechaHoy,
            'estado': 'pendiente',
            'concepto': tipo['nombre'],
            'registrado_por': idUsuario,
            'created_at': now,
            'updated_at': now,
            'sincronizado': 0,
          });
          cuotasPendientes = await txn.rawQuery(
            'SELECT * FROM cuota WHERE id_cuota = ?',
            [idCuotaNueva],
          );
        } else {
          throw Exception(
            'El conductor ya no tiene cuotas pendientes por pagar.',
          );
        }
      }

      double totalPendiente = 0;
      for (final q in cuotasPendientes) {
        final m = (q['monto'] as num).toDouble();
        final p = (q['monto_pagado'] as num?)?.toDouble() ?? 0.0;
        totalPendiente += (m - p);
      }

      if (montoACobrar > (totalPendiente + 0.01)) {
        throw Exception(
          'El monto ingresado (Bs. $montoACobrar) supera lo que falta pagar (Bs. ${totalPendiente.toStringAsFixed(2)}).',
        );
      }

      double restante = montoACobrar;
      String primerNroRecibo = '';
      String primerIdPago = '';
      String primerIdCuota = '';
      int cuotasAfectadas = 0;

      for (final q in cuotasPendientes) {
        if (restante <= 0.001) break;

        final idCuota = q['id_cuota'].toString();
        final montoCuota = (q['monto'] as num).toDouble();
        final pagadoAntes = (q['monto_pagado'] as num?)?.toDouble() ?? 0.0;
        final saldoCuota = montoCuota - pagadoAntes;

        final abono = (restante >= saldoCuota) ? saldoCuota : restante;
        final nroRecibo = await siguienteNroRecibo(txn: txn);
        final idPago = _uuid.v4();

        if (primerNroRecibo.isEmpty) {
          primerNroRecibo = nroRecibo;
          primerIdPago = idPago;
          primerIdCuota = idCuota;
        }

        await txn.insert('pago', {
          'id_pago': idPago,
          'id_cuota': idCuota,
          'monto': abono,
          'fecha': fechaHoy,
          'metodo': metodo.toLowerCase().trim(),
          'nro_recibo': nroRecibo,
          'id_usuario': idUsuario,
          'created_at': now,
          'updated_at': now,
          'sincronizado': 0,
        });

        final nuevoPagado = pagadoAntes + abono;
        final nuevoEstado = nuevoPagado >= (montoCuota - 0.001)
            ? 'pagado'
            : 'parcial';

        await txn.update(
          'cuota',
          {
            'monto_pagado': nuevoPagado,
            'estado': nuevoEstado,
            'updated_at': now,
            'sincronizado': 0,
          },
          where: 'id_cuota = ?',
          whereArgs: [idCuota],
        );

        cuotasAfectadas++;
        restante -= abono;
      }

      final cond = (await txn.query(
        'conductor',
        where: 'id_conductor = ?',
        whereArgs: [idConductor],
      )).first;
      final tipo = (await txn.query(
        'tipo_cuota',
        where: 'id_tipo_cuota = ?',
        whereArgs: [idTipoCuota],
      )).first;

      // Calculamos el desglose acumulado de Efectivo y QR de la cuota cobrada para el recibo
      final desglose = primerIdCuota.isNotEmpty
          ? await obtenerDesgloseMetodosCuota(primerIdCuota, txn: txn)
          : const {'efectivo': 0.0, 'qr': 0.0, 'total_acumulado': 0.0};

      return {
        'id_pago': primerIdPago,
        'id_cuota': primerIdCuota,
        'nro_recibo': primerNroRecibo,
        'fecha': fechaHoy,
        'monto_pagado': montoACobrar,
        'total_cuota': totalPendiente,
        'saldo_restante': (totalPendiente - montoACobrar).clamp(
          0.0,
          double.infinity,
        ),
        'metodo': metodo,
        'desglose_efectivo': desglose['efectivo'] ?? 0.0,
        'desglose_qr': desglose['qr'] ?? 0.0,
        'total_acumulado_cuota': desglose['total_acumulado'] ?? montoACobrar,
        'conductor_nombre': cond['nombre'],
        'conductor_ci': cond['ci'],
        'tipo_nombre': tipo['nombre'],
        'concepto': tipo['nombre'],
        'cuotas_afectadas': cuotasAfectadas,
      };
    });
  }

  // ---------------------------------------------------------------------------
  // 1. CORRELATIVO ÚNICO DE RECIBO (REC-YYYY-NNNNNN)
  // ---------------------------------------------------------------------------
  /// Genera el siguiente número correlativo de recibo para el año actual.
  /// Si se pasa un objeto [txn], se ejecuta dentro de dicha transacción.
  Future<String> siguienteNroRecibo({Transaction? txn}) async {
    final anioActual = DateTime.now().year.toString();
    final prefijo = 'REC-$anioActual-';

    final executor = txn ?? await _dh.database;
    final res = await executor.rawQuery(
      '''
      SELECT nro_recibo 
      FROM pago 
      WHERE nro_recibo LIKE ? 
      ORDER BY nro_recibo DESC 
      LIMIT 1
    ''',
      ['$prefijo%'],
    );

    if (res.isEmpty) {
      return '${prefijo}000001';
    }

    final ultimo = res.first['nro_recibo']?.toString() ?? '';
    final parteNumero = ultimo.replaceFirst(prefijo, '');
    final correlativo = int.tryParse(parteNumero) ?? 0;
    final siguiente = correlativo + 1;

    return '$prefijo${siguiente.toString().padLeft(6, '0')}';
  }

  // ---------------------------------------------------------------------------
  // 2. REGISTRAR PAGO (TRANSACCIÓN ATÓMICA DE 3 TOQUES)
  // ---------------------------------------------------------------------------
  /// Registra un abono o pago total a una deuda existente.
  /// Valida saldos, recalcula el estado de la cuota y emite el recibo correlativo.
  Future<Map<String, dynamic>> registrarPago({
    required String idCuota,
    required double monto,
    String metodo = 'efectivo',
    String? observacion,
    required String idUsuario,
  }) async {
    if (monto < 1) {
      throw Exception('El monto a cobrar debe ser de al menos Bs. 1.00.');
    }

    final db = await _dh.database;

    return await db.transaction<Map<String, dynamic>>((txn) async {
      // 1. Obtener datos actuales de la cuota
      final cuotas = await txn.rawQuery(
        '''
        SELECT q.*, c.nombre AS conductor_nombre, c.ci AS conductor_ci, t.nombre AS tipo_nombre
        FROM cuota q
        JOIN conductor c ON c.id_conductor = q.id_conductor
        JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
        WHERE q.id_cuota = ?
        LIMIT 1
      ''',
        [idCuota],
      );

      if (cuotas.isEmpty) {
        throw Exception('La cuota solicitada no existe.');
      }

      final cuota = cuotas.first;
      final estadoActual =
          cuota['estado']?.toString().toLowerCase() ?? 'pendiente';

      if (estadoActual == 'anulado') {
        throw Exception('No se puede cobrar una cuota que ha sido anulada.');
      }

      final totalDeuda = (cuota['monto'] as num).toDouble();
      final montoPagadoActual =
          (cuota['monto_pagado'] as num?)?.toDouble() ?? 0.0;
      final saldoActual = totalDeuda - montoPagadoActual;

      // Validación con margen de centavos para redondeo
      if (monto > (saldoActual + 0.01)) {
        throw Exception(
          'El monto ingresado (Bs. ${monto.toStringAsFixed(2)}) supera el saldo restante de la deuda (Bs. ${saldoActual.toStringAsFixed(2)}).',
        );
      }

      // 2. Generar correlativo de recibo único
      final nroRecibo = await siguienteNroRecibo(txn: txn);
      final idPago = _uuid.v4();
      final now = _nowIso();
      final fechaHoy = now.substring(0, 10);

      // 3. Insertar pago
      await txn.insert('pago', {
        'id_pago': idPago,
        'id_cuota': idCuota,
        'monto': monto,
        'fecha': fechaHoy,
        'metodo': metodo.toLowerCase().trim(),
        'nro_recibo': nroRecibo,
        'observacion': (observacion != null && observacion.trim().isNotEmpty)
            ? observacion.trim()
            : null,
        'id_usuario': idUsuario,
        'created_at': now,
        'updated_at': now,
        'sincronizado': 0,
      });

      // 4. Recalcular nuevo monto pagado y nuevo estado de la cuota
      final nuevoPagado = montoPagadoActual + monto;
      final String nuevoEstado;
      if (nuevoPagado >= (totalDeuda - 0.001)) {
        nuevoEstado = 'pagado';
      } else if (nuevoPagado > 0) {
        nuevoEstado = 'parcial';
      } else {
        nuevoEstado = 'pendiente';
      }

      await txn.update(
        'cuota',
        {
          'monto_pagado': nuevoPagado,
          'estado': nuevoEstado,
          'updated_at': now,
          'sincronizado': 0,
        },
        where: 'id_cuota = ?',
        whereArgs: [idCuota],
      );

      final nuevoSaldo = (totalDeuda - nuevoPagado).clamp(0.0, double.infinity);

      // Calculamos cuánto lleva pagado esta cuota en Efectivo y cuánto por QR
      final desglose = await obtenerDesgloseMetodosCuota(idCuota, txn: txn);

      // 5. Retornar paquete de confirmación completo para mostrar/imprimir recibo
      return {
        'id_pago': idPago,
        'nro_recibo': nroRecibo,
        'fecha': fechaHoy,
        'hora': now.length >= 19 ? now.substring(11, 19) : '',
        'monto_pagado': monto,
        'metodo': metodo,
        'desglose_efectivo': desglose['efectivo'] ?? 0.0,
        'desglose_qr': desglose['qr'] ?? 0.0,
        'total_acumulado_cuota': desglose['total_acumulado'] ?? nuevoPagado,
        'observacion': observacion,
        'id_cuota': idCuota,
        'tipo_nombre': cuota['tipo_nombre'],
        'concepto': cuota['concepto'] ?? cuota['tipo_nombre'],
        'conductor_nombre': cuota['conductor_nombre'],
        'conductor_ci': cuota['conductor_ci'],
        'total_cuota': totalDeuda,
        'saldo_restante': nuevoSaldo,
        'nuevo_estado': nuevoEstado,
      };
    });
  }

  // ---------------------------------------------------------------------------
  // 3. DEUDAS DE CONDUCTOR (PARA COBRAR)
  // ---------------------------------------------------------------------------
  /// Retorna las cuotas activas que tienen saldo pendiente de un conductor.
  Future<List<Map<String, dynamic>>> deudasDeConductor(
    String idConductor,
  ) async {
    final db = await _dh.database;
    return db.rawQuery(
      '''
      SELECT 
        q.*,
        t.nombre AS tipo_nombre,
        c.nombre AS conductor_nombre,
        c.ci AS conductor_ci,
        (q.monto - COALESCE(q.monto_pagado, 0)) AS saldo
      FROM cuota q
      JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
      JOIN conductor c ON c.id_conductor = q.id_conductor
      WHERE q.id_conductor = ?
        AND LOWER(q.estado) IN ('pendiente', 'parcial')
        AND (q.monto - COALESCE(q.monto_pagado, 0)) > 0
      ORDER BY q.fecha ASC, q.created_at ASC
    ''',
      [idConductor],
    );
  }

  // ---------------------------------------------------------------------------
  // 4. ESTADO DE CUENTA INTEGRAL (CONDUCTOR O TESORERO)
  // ---------------------------------------------------------------------------
  /// Obtiene los totales acumulados, lista de todas las cuotas y pagos de un conductor.
  Future<Map<String, dynamic>> estadoDeCuenta(String idConductor) async {
    final db = await _dh.database;

    // Conductor
    final condRes = await db.query(
      'conductor',
      where: 'id_conductor = ?',
      whereArgs: [idConductor],
      limit: 1,
    );
    if (condRes.isEmpty) {
      throw Exception('Conductor no encontrado.');
    }
    final conductor = condRes.first;

    // Cuotas
    final cuotas = await db.rawQuery(
      '''
      SELECT 
        q.*,
        t.nombre AS tipo_nombre,
        (q.monto - COALESCE(q.monto_pagado, 0)) AS saldo
      FROM cuota q
      JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
      WHERE q.id_conductor = ?
      ORDER BY q.fecha DESC, q.created_at DESC
    ''',
      [idConductor],
    );

    // Pagos
    final pagos = await db.rawQuery(
      '''
      SELECT 
        p.*,
        q.concepto,
        t.nombre AS tipo_nombre,
        u.nombre AS cobrador_nombre
      FROM pago p
      JOIN cuota q ON q.id_cuota = p.id_cuota
      JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
      LEFT JOIN usuario u ON u.id_usuario = p.id_usuario
      WHERE q.id_conductor = ?
      ORDER BY p.fecha DESC, p.created_at DESC
    ''',
      [idConductor],
    );

    double totalDebe = 0.0;
    double totalPagado = 0.0;
    double saldoPendiente = 0.0;

    for (final c in cuotas) {
      final estado = c['estado']?.toString().toLowerCase();
      if (estado == 'anulado') continue;

      final monto = (c['monto'] as num).toDouble();
      final pagado = (c['monto_pagado'] as num?)?.toDouble() ?? 0.0;
      totalDebe += monto;
      totalPagado += pagado;
      saldoPendiente += (monto - pagado).clamp(0.0, double.infinity);
    }

    return {
      'conductor': conductor,
      'total_debe': totalDebe,
      'total_pagado': totalPagado,
      'saldo_pendiente': saldoPendiente,
      'cuotas': cuotas,
      'pagos': pagos,
    };
  }

  // ---------------------------------------------------------------------------
  // 5. CREACIÓN DE DEUDA INDIVIDUAL
  // ---------------------------------------------------------------------------
  Future<String> crearCuota({
    required String idConductor,
    required String idTipoCuota,
    required double monto,
    String? concepto,
    String? fechaVencimiento,
    String? fecha,
    required String registradoPor,
    String? idReunion,
    String? idRonda,
  }) async {
    if (monto <= 0) {
      throw Exception('El monto de la deuda debe ser mayor a 0 Bs.');
    }

    final db = await _dh.database;
    final idCuota = _uuid.v4();
    final now = _nowIso();

    await db.insert('cuota', {
      'id_cuota': idCuota,
      'id_conductor': idConductor,
      'id_tipo_cuota': idTipoCuota,
      'monto': monto,
      'monto_pagado': 0.0,
      'fecha': fecha ?? now.substring(0, 10),
      'fecha_vencimiento': fechaVencimiento,
      'concepto': concepto?.trim(),
      'registrado_por': registradoPor,
      'estado': 'pendiente',
      'id_reunion': idReunion,
      'id_ronda': idRonda,
      'created_at': now,
      'updated_at': now,
      'sincronizado': 0,
    });

    return idCuota;
  }

  // ---------------------------------------------------------------------------
  // 6. COBRO MASIVO (TRANSACCIÓN TODO O NADA CON ID_LOTE)
  // ---------------------------------------------------------------------------
  /// Genera una misma cuota a todos los conductores activos (ej. Canastón Navideño),
  /// permitiendo excluir conductores específicos.
  Future<Map<String, dynamic>> crearCobroMasivo({
    required String idTipoCuota,
    required double monto,
    required String concepto,
    String? fechaVencimiento,
    String? fecha,
    required String registradoPor,
    List<String> idsConductoresExcluidos = const [],
  }) async {
    if (monto <= 0) {
      throw Exception('El monto del cobro masivo debe ser mayor a 0 Bs.');
    }

    final db = await _dh.database;
    final now = _nowIso();
    final fechaHoy = fecha ?? now.substring(0, 10);
    final idLote = _uuid.v4();

    return await db.transaction<Map<String, dynamic>>((txn) async {
      final conductores = await txn.rawQuery('''
        SELECT id_conductor, nombre 
        FROM conductor 
        WHERE LOWER(estado) = 'activo'
      ''');

      final conductoresAfectados = conductores.where((c) {
        final id = c['id_conductor']?.toString();
        return id != null && !idsConductoresExcluidos.contains(id);
      }).toList();

      if (conductoresAfectados.isEmpty) {
        throw Exception(
          'No hay conductores activos seleccionados para aplicar el cobro masivo.',
        );
      }

      final batch = txn.batch();
      for (final c in conductoresAfectados) {
        batch.insert('cuota', {
          'id_cuota': _uuid.v4(),
          'id_conductor': c['id_conductor'],
          'id_tipo_cuota': idTipoCuota,
          'monto': monto,
          'monto_pagado': 0.0,
          'fecha': fechaHoy,
          'fecha_vencimiento': fechaVencimiento,
          'concepto': concepto.trim(),
          'id_lote': idLote,
          'registrado_por': registradoPor,
          'estado': 'pendiente',
          'created_at': now,
          'updated_at': now,
          'sincronizado': 0,
        });
      }

      await batch.commit(noResult: true);

      final totalBs = monto * conductoresAfectados.length;

      return {
        'id_lote': idLote,
        'cantidad_conductores': conductoresAfectados.length,
        'monto_individual': monto,
        'total_generado_bs': totalBs,
      };
    });
  }

  // ---------------------------------------------------------------------------
  // 7. CAJA DEL DÍA / HISTORIAL DE PAGOS
  // ---------------------------------------------------------------------------
  /// Consulta los pagos cobrados en una fecha (por defecto hoy).
  Future<Map<String, dynamic>> pagosDelDia({String? fecha}) async {
    final db = await _dh.database;
    final fechaFiltro = fecha ?? _hoyFecha();

    final pagos = await db.rawQuery(
      '''
      SELECT 
        p.*,
        c.nombre AS conductor_nombre,
        c.ci AS conductor_ci,
        c.foto AS conductor_foto,
        t.nombre AS tipo_nombre,
        COALESCE(q.concepto, t.nombre) AS concepto_cuota,
        u.nombre AS cobrador_nombre
      FROM pago p
      JOIN cuota q ON q.id_cuota = p.id_cuota
      JOIN conductor c ON c.id_conductor = q.id_conductor
      JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
      LEFT JOIN usuario u ON u.id_usuario = p.id_usuario
      WHERE p.fecha = ?
      ORDER BY p.created_at DESC
    ''',
      [fechaFiltro],
    );

    double total = 0.0;
    double totalEfectivo = 0.0;
    double totalQr = 0.0;
    double totalTransferencia = 0.0;

    for (final p in pagos) {
      final m = (p['monto'] as num).toDouble();
      final metodo = p['metodo']?.toString().toLowerCase() ?? 'efectivo';
      total += m;
      if (metodo == 'efectivo') {
        totalEfectivo += m;
      } else if (metodo == 'qr') {
        totalQr += m;
      } else if (metodo == 'transferencia') {
        totalTransferencia += m;
      }
    }

    return {
      'fecha': fechaFiltro,
      'pagos': pagos,
      'total_dia': total,
      'total_efectivo': totalEfectivo,
      'total_qr': totalQr,
      'total_transferencia': totalTransferencia,
      'cantidad_cobros': pagos.length,
    };
  }

  // ---------------------------------------------------------------------------
  // 8. RESUMEN DEL PANEL DE HACIENDA
  // ---------------------------------------------------------------------------
  /// Resumen ejecutivo: recaudado hoy, del mes, pendiente total y top 5 deudores.
  Future<Map<String, dynamic>> resumenHacienda() async {
    final db = await _dh.database;
    final hoy = _hoyFecha();
    final inicioMes = '${hoy.substring(0, 7)}-01';

    // 1. Recaudado hoy
    final hoyRes = await db.rawQuery(
      'SELECT COALESCE(SUM(monto), 0) AS total FROM pago WHERE fecha = ?',
      [hoy],
    );
    final recaudadoHoy = (hoyRes.first['total'] as num?)?.toDouble() ?? 0.0;

    // 2. Recaudado del mes
    final mesRes = await db.rawQuery(
      'SELECT COALESCE(SUM(monto), 0) AS total FROM pago WHERE fecha >= ? AND fecha <= ?',
      [inicioMes, hoy],
    );
    final recaudadoMes = (mesRes.first['total'] as num?)?.toDouble() ?? 0.0;

    // 3. Pendiente exigible de la línea (vencidas hasta hoy o sin fecha futura)
    final pendRes = await db.rawQuery(
      '''
      SELECT 
        COALESCE(SUM(monto - COALESCE(monto_pagado, 0)), 0) AS total_pendiente,
        COUNT(DISTINCT id_conductor) AS conductores_deudores
      FROM cuota 
      WHERE LOWER(estado) IN ('pendiente', 'parcial')
        AND (monto - COALESCE(monto_pagado, 0)) > 0.001
        AND (
          fecha_vencimiento IS NULL
          OR TRIM(fecha_vencimiento) = ''
          OR SUBSTR(TRIM(fecha_vencimiento), 1, 10) <= ?
        )
    ''',
      [hoy],
    );
    final pendienteTotal =
        (pendRes.first['total_pendiente'] as num?)?.toDouble() ?? 0.0;
    final conductoresDeudores =
        (pendRes.first['conductores_deudores'] as num?)?.toInt() ?? 0;

    // 4. Top 5 deudores (solo cuotas vencidas o que vencen hoy; excluye futuras)
    final topDeudores = await db.rawQuery(
      '''
      SELECT 
        c.id_conductor,
        c.nombre AS conductor_nombre,
        c.ci AS conductor_ci,
        c.foto AS conductor_foto,
        SUM(q.monto - COALESCE(q.monto_pagado, 0)) AS deuda_total,
        COUNT(q.id_cuota) AS cantidad_cuotas
      FROM cuota q
      JOIN conductor c ON c.id_conductor = q.id_conductor
      WHERE LOWER(q.estado) IN ('pendiente', 'parcial')
        AND (q.monto - COALESCE(q.monto_pagado, 0)) > 0.001
        AND (
          q.fecha_vencimiento IS NULL
          OR TRIM(q.fecha_vencimiento) = ''
          OR SUBSTR(TRIM(q.fecha_vencimiento), 1, 10) <= ?
        )
      GROUP BY c.id_conductor, c.nombre, c.ci, c.foto
      ORDER BY deuda_total DESC
      LIMIT 5
    ''',
      [hoy],
    );

    // 5. Historial últimos 6 meses para gráfico
    final historialMeses = await db.rawQuery('''
      SELECT 
        SUBSTR(fecha, 1, 7) AS mes,
        SUM(monto) AS total
      FROM pago
      GROUP BY SUBSTR(fecha, 1, 7)
      ORDER BY mes DESC
      LIMIT 6
    ''');

    return {
      'recaudado_hoy': recaudadoHoy,
      'recaudado_mes': recaudadoMes,
      'pendiente_total': pendienteTotal,
      'conductores_deudores': conductoresDeudores,
      'top_deudores': topDeudores,
      'historial_meses': historialMeses.reversed.toList(),
    };
  }

  // ---------------------------------------------------------------------------
  // 8.b DASHBOARD AVANZADO DE CUOTAS
  // ---------------------------------------------------------------------------
  /// Datos consolidados para el dashboard: recaudación del período, cartera,
  /// serie mensual, desglose por concepto y método, estados y últimos pagos.
  Future<Map<String, dynamic>> dashboardCuotas({
    String? fechaDesde,
    String? fechaHasta,
  }) async {
    final db = await _dh.database;
    final hoy = _hoyFecha();

    final condiciones = <String>[];
    final args = <Object?>[];
    if (fechaDesde != null && fechaDesde.isNotEmpty) {
      condiciones.add('SUBSTR(p.fecha, 1, 10) >= ?');
      args.add(fechaDesde);
    }
    if (fechaHasta != null && fechaHasta.isNotEmpty) {
      condiciones.add('SUBSTR(p.fecha, 1, 10) <= ?');
      args.add(fechaHasta);
    }
    final wherePago = condiciones.isEmpty
        ? ''
        : 'WHERE ${condiciones.join(' AND ')}';

    // 1. Totales del período seleccionado.
    final resumen = await db.rawQuery('''
      SELECT
        COALESCE(SUM(p.monto), 0) AS recaudado,
        COUNT(p.id_pago) AS cantidad_pagos
      FROM pago p
      $wherePago
    ''', args);
    final recaudado = (resumen.first['recaudado'] as num?)?.toDouble() ?? 0.0;
    final cantidadPagos =
        (resumen.first['cantidad_pagos'] as num?)?.toInt() ?? 0;

    // 2. Recaudado hoy (independiente del filtro).
    final hoyRes = await db.rawQuery(
      'SELECT COALESCE(SUM(monto), 0) AS total FROM pago WHERE SUBSTR(fecha, 1, 10) = ?',
      [hoy],
    );
    final recaudadoHoy = (hoyRes.first['total'] as num?)?.toDouble() ?? 0.0;

    // 3. Cartera total: comprometido, cobrado, pendiente y deudores (exigibles hasta hoy).
    final cartera = await db.rawQuery(
      '''
      SELECT
        COALESCE(SUM(q.monto), 0) AS comprometido,
        COALESCE(SUM(COALESCE(q.monto_pagado, 0)), 0) AS pagado,
        COALESCE(SUM(
          CASE WHEN LOWER(q.estado) IN ('pendiente', 'parcial')
            THEN (q.monto - COALESCE(q.monto_pagado, 0)) ELSE 0 END
        ), 0) AS pendiente,
        COUNT(DISTINCT CASE
          WHEN LOWER(q.estado) IN ('pendiente', 'parcial')
            AND (q.monto - COALESCE(q.monto_pagado, 0)) > 0.001
            AND (
              q.fecha_vencimiento IS NULL
              OR TRIM(q.fecha_vencimiento) = ''
              OR SUBSTR(TRIM(q.fecha_vencimiento), 1, 10) <= ?
            )
          THEN q.id_conductor END) AS deudores
      FROM cuota q
      WHERE LOWER(q.estado) != 'anulado'
    ''',
      [hoy],
    );
    final comprometido =
        (cartera.first['comprometido'] as num?)?.toDouble() ?? 0.0;
    final pagado = (cartera.first['pagado'] as num?)?.toDouble() ?? 0.0;
    final pendiente = (cartera.first['pendiente'] as num?)?.toDouble() ?? 0.0;
    final deudores = (cartera.first['deudores'] as num?)?.toInt() ?? 0;

    // 4. Estados de las cuotas activas (misma lógica que la lista principal).
    final cuotas = await listarCuotasConResumen();
    var completadas = 0;
    var enCobro = 0;
    var pendientes = 0;
    for (final c in cuotas) {
      switch (c['estado_calculado']?.toString()) {
        case 'completada':
          completadas++;
          break;
        case 'en_cobro':
          enCobro++;
          break;
        default:
          pendientes++;
      }
    }

    // 5. Serie de los últimos 6 meses (con meses en cero incluidos).
    final ahora = DateTime.now();
    final inicioSerie = DateTime(ahora.year, ahora.month - 5, 1);
    final inicioSerieStr = inicioSerie.toIso8601String().substring(0, 10);
    final serieRaw = await db.rawQuery(
      '''
      SELECT
        SUBSTR(p.fecha, 1, 7) AS mes,
        COALESCE(SUM(p.monto), 0) AS total,
        COUNT(p.id_pago) AS pagos
      FROM pago p
      WHERE p.fecha >= ?
      GROUP BY SUBSTR(p.fecha, 1, 7)
      ORDER BY mes ASC
    ''',
      [inicioSerieStr],
    );

    final porMes = <String, Map<String, dynamic>>{
      for (final r in serieRaw) r['mes'].toString(): r,
    };
    final serieMensual = <Map<String, dynamic>>[];
    for (var i = 0; i < 6; i++) {
      final fecha = DateTime(ahora.year, ahora.month - 5 + i, 1);
      final clave = '${fecha.year}-${fecha.month.toString().padLeft(2, '0')}';
      final fila = porMes[clave];
      serieMensual.add({
        'mes': clave,
        'total': (fila?['total'] as num?)?.toDouble() ?? 0.0,
        'pagos': (fila?['pagos'] as num?)?.toInt() ?? 0,
      });
    }

    // 6. Recaudado y pendiente por tipo de cuota (incluye id_tipo_cuota y categoría
    // para abrir el dashboard individual de cada cuota al tocarla).
    final pagosPorTipo = await db.rawQuery('''
      SELECT
        t.id_tipo_cuota,
        t.nombre AS tipo_nombre,
        t.categoria,
        t.descripcion,
        t.monto_sugerido,
        COALESCE(SUM(p.monto), 0) AS recaudado,
        COUNT(p.id_pago) AS pagos
      FROM pago p
      JOIN cuota q ON q.id_cuota = p.id_cuota
      JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
      $wherePago
      GROUP BY t.id_tipo_cuota, t.nombre, t.categoria, t.descripcion, t.monto_sugerido
    ''', args);

    final pendientePorTipo = await db.rawQuery('''
      SELECT
        t.id_tipo_cuota,
        t.nombre AS tipo_nombre,
        t.categoria,
        t.descripcion,
        t.monto_sugerido,
        COALESCE(SUM(q.monto - COALESCE(q.monto_pagado, 0)), 0) AS pendiente
      FROM tipo_cuota t
      JOIN cuota q ON q.id_tipo_cuota = t.id_tipo_cuota
      WHERE LOWER(q.estado) IN ('pendiente', 'parcial')
        AND (q.monto - COALESCE(q.monto_pagado, 0)) > 0.001
      GROUP BY t.id_tipo_cuota, t.nombre, t.categoria, t.descripcion, t.monto_sugerido
    ''');

    final tipos = <String, Map<String, dynamic>>{};
    for (final r in pagosPorTipo) {
      final idTipo = r['id_tipo_cuota']?.toString() ?? '';
      final nombre = r['tipo_nombre']?.toString() ?? 'Sin nombre';
      final key = idTipo.isNotEmpty ? idTipo : nombre;
      tipos[key] = {
        'id_tipo_cuota': idTipo,
        'tipo_nombre': nombre,
        'categoria': r['categoria']?.toString() ?? '',
        'descripcion': r['descripcion']?.toString() ?? '',
        'monto_sugerido': (r['monto_sugerido'] as num?)?.toDouble() ?? 0.0,
        'recaudado': (r['recaudado'] as num?)?.toDouble() ?? 0.0,
        'pendiente': 0.0,
        'pagos': (r['pagos'] as num?)?.toInt() ?? 0,
      };
    }
    for (final r in pendientePorTipo) {
      final idTipo = r['id_tipo_cuota']?.toString() ?? '';
      final nombre = r['tipo_nombre']?.toString() ?? 'Sin nombre';
      final key = idTipo.isNotEmpty ? idTipo : nombre;
      final actual =
          tipos[key] ??
          {
            'id_tipo_cuota': idTipo,
            'tipo_nombre': nombre,
            'categoria': r['categoria']?.toString() ?? '',
            'descripcion': r['descripcion']?.toString() ?? '',
            'monto_sugerido': (r['monto_sugerido'] as num?)?.toDouble() ?? 0.0,
            'recaudado': 0.0,
            'pendiente': 0.0,
            'pagos': 0,
          };
      actual['pendiente'] = (r['pendiente'] as num?)?.toDouble() ?? 0.0;
      tipos[key] = actual;
    }
    final porTipo = tipos.values.toList()
      ..sort((a, b) {
        final ra = (a['recaudado'] as num).toDouble();
        final rb = (b['recaudado'] as num).toDouble();
        return rb.compareTo(ra);
      });

    // 7. Recaudado por método de pago (incluye total en Bs., cantidad de pagos y conductores únicos).
    final porMetodo = await db.rawQuery('''
      SELECT
        CASE
          WHEN LOWER(TRIM(COALESCE(p.metodo, ''))) LIKE '%qr%' THEN 'qr'
          ELSE 'efectivo'
        END AS metodo,
        COALESCE(SUM(p.monto), 0) AS total,
        COUNT(p.id_pago) AS pagos,
        COUNT(DISTINCT q.id_conductor) AS personas
      FROM pago p
      LEFT JOIN cuota q ON q.id_cuota = p.id_cuota
      $wherePago
      GROUP BY
        CASE
          WHEN LOWER(TRIM(COALESCE(p.metodo, ''))) LIKE '%qr%' THEN 'qr'
          ELSE 'efectivo'
        END
      ORDER BY total DESC
    ''', args);

    // 8. Top 5 deudores (solo cuotas vencidas o que vencen hoy; excluye cuotas futuras).
    final topDeudores = await db.rawQuery(
      '''
      SELECT
        c.id_conductor,
        c.nombre AS conductor_nombre,
        c.ci AS conductor_ci,
        c.foto AS conductor_foto,
        SUM(q.monto - COALESCE(q.monto_pagado, 0)) AS deuda_total,
        COUNT(q.id_cuota) AS cantidad_cuotas
      FROM cuota q
      JOIN conductor c ON c.id_conductor = q.id_conductor
      WHERE LOWER(q.estado) IN ('pendiente', 'parcial')
        AND (q.monto - COALESCE(q.monto_pagado, 0)) > 0.001
        AND (
          q.fecha_vencimiento IS NULL
          OR TRIM(q.fecha_vencimiento) = ''
          OR SUBSTR(TRIM(q.fecha_vencimiento), 1, 10) <= ?
        )
      GROUP BY c.id_conductor, c.nombre, c.ci, c.foto
      ORDER BY deuda_total DESC
      LIMIT 5
    ''',
      [hoy],
    );

    // 9. Últimos pagos del período.
    final ultimosPagos = await db.rawQuery('''
      SELECT
        p.id_pago,
        p.monto,
        p.fecha,
        p.metodo,
        p.nro_recibo,
        c.nombre AS conductor_nombre,
        COALESCE(q.concepto, t.nombre) AS concepto
      FROM pago p
      JOIN cuota q ON q.id_cuota = p.id_cuota
      JOIN conductor c ON c.id_conductor = q.id_conductor
      JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
      $wherePago
      ORDER BY p.fecha DESC, p.created_at DESC
      LIMIT 50
    ''', args);

    return {
      'fecha_desde': fechaDesde,
      'fecha_hasta': fechaHasta,
      'recaudado': recaudado,
      'cantidad_pagos': cantidadPagos,
      'ticket_promedio': cantidadPagos > 0 ? recaudado / cantidadPagos : 0.0,
      'recaudado_hoy': recaudadoHoy,
      'comprometido': comprometido,
      'pagado': pagado,
      'pendiente': pendiente,
      'deudores': deudores,
      'efectividad': comprometido > 0 ? (pagado / comprometido) * 100 : 0.0,
      'serie_mensual': serieMensual,
      'por_tipo': porTipo,
      'por_metodo': porMetodo,
      'top_deudores': topDeudores,
      'ultimos_pagos': ultimosPagos,
      'estados_cuotas': {
        'completadas': completadas,
        'en_cobro': enCobro,
        'pendientes': pendientes,
      },
    };
  }

  // ---------------------------------------------------------------------------
  // 8.c DASHBOARD DEPENDIENTE POR CUOTA (TIPO DE CUOTA)
  // ---------------------------------------------------------------------------
  /// Datos consolidados de UNA cuota específica: avance general, cronograma por
  /// fecha/periodo, métodos de pago, estados, deudores y pagos de esa cuota.
  Future<Map<String, dynamic>> dashboardPorCuota(String idTipoCuota) async {
    final db = await _dh.database;
    final hoy = _hoyFecha();

    final infoRes = await db.query(
      'tipo_cuota',
      where: 'id_tipo_cuota = ?',
      whereArgs: [idTipoCuota],
      limit: 1,
    );
    if (infoRes.isEmpty) {
      throw Exception('La cuota solicitada no existe.');
    }
    final info = infoRes.first;

    // 1. Resumen de todas las cuotas (cronograma) del tipo, sin anuladas.
    final resumen = await db.rawQuery(
      '''
      SELECT
        COUNT(*) AS total_cuotas,
        COUNT(DISTINCT q.id_conductor) AS conductores,
        COALESCE(SUM(q.monto), 0) AS meta,
        COALESCE(SUM(COALESCE(q.monto_pagado, 0)), 0) AS recaudado,
        COALESCE(SUM(
          CASE WHEN (q.monto - COALESCE(q.monto_pagado, 0)) > 0.001
            THEN (q.monto - COALESCE(q.monto_pagado, 0)) ELSE 0 END
        ), 0) AS pendiente,
        COALESCE(SUM(
          CASE WHEN q.monto > 0
            AND COALESCE(q.monto_pagado, 0) >= (q.monto - 0.001)
            THEN 1 ELSE 0 END
        ), 0) AS pagadas,
        COALESCE(SUM(
          CASE WHEN COALESCE(q.monto_pagado, 0) > 0.001
            AND COALESCE(q.monto_pagado, 0) < (q.monto - 0.001)
            THEN 1 ELSE 0 END
        ), 0) AS parciales,
        COALESCE(SUM(
          CASE WHEN COALESCE(q.monto_pagado, 0) <= 0.001 AND q.monto > 0
            THEN 1 ELSE 0 END
        ), 0) AS pendientes
      FROM cuota q
      WHERE q.id_tipo_cuota = ? AND LOWER(q.estado) != 'anulado'
    ''',
      [idTipoCuota],
    );

    final meta = (resumen.first['meta'] as num?)?.toDouble() ?? 0.0;
    final recaudado = (resumen.first['recaudado'] as num?)?.toDouble() ?? 0.0;
    final pendiente = (resumen.first['pendiente'] as num?)?.toDouble() ?? 0.0;
    final totalCuotas = (resumen.first['total_cuotas'] as num?)?.toInt() ?? 0;
    final pagadas = (resumen.first['pagadas'] as num?)?.toInt() ?? 0;
    final parciales = (resumen.first['parciales'] as num?)?.toInt() ?? 0;
    final pendientes = (resumen.first['pendientes'] as num?)?.toInt() ?? 0;

    // 2. Conductores al día vs. con deuda exigible hasta hoy.
    final porConductor = await db.rawQuery(
      '''
      SELECT
        COUNT(*) AS conductores,
        COALESCE(SUM(CASE WHEN deuda <= 0.001 THEN 1 ELSE 0 END), 0) AS al_dia,
        COALESCE(SUM(CASE WHEN deuda > 0.001 THEN 1 ELSE 0 END), 0) AS deben
      FROM (
        SELECT
          q.id_conductor,
          SUM(
            CASE
              WHEN LOWER(q.estado) IN ('pendiente', 'parcial')
                AND (
                  q.fecha_vencimiento IS NULL
                  OR TRIM(q.fecha_vencimiento) = ''
                  OR SUBSTR(TRIM(q.fecha_vencimiento), 1, 10) <= ?
                )
              THEN (q.monto - COALESCE(q.monto_pagado, 0))
              ELSE 0
            END
          ) AS deuda
        FROM cuota q
        WHERE q.id_tipo_cuota = ? AND LOWER(q.estado) != 'anulado'
        GROUP BY q.id_conductor
      )
    ''',
      [hoy, idTipoCuota],
    );
    final conductores =
        (porConductor.first['conductores'] as num?)?.toInt() ?? 0;
    final alDia = (porConductor.first['al_dia'] as num?)?.toInt() ?? 0;
    final deben = (porConductor.first['deben'] as num?)?.toInt() ?? 0;

    // 3. Cobros vencidos vs. por vencer.
    final vencimiento = await db.rawQuery(
      '''
      SELECT
        COALESCE(SUM(CASE WHEN COALESCE(q.fecha_vencimiento, q.fecha) < ?
          AND (q.monto - COALESCE(q.monto_pagado, 0)) > 0.001
          THEN (q.monto - COALESCE(q.monto_pagado, 0)) ELSE 0 END), 0) AS monto_vencido,
        COALESCE(SUM(CASE WHEN COALESCE(q.fecha_vencimiento, q.fecha) < ?
          AND (q.monto - COALESCE(q.monto_pagado, 0)) > 0.001
          THEN 1 ELSE 0 END), 0) AS cuotas_vencidas,
        COALESCE(SUM(CASE WHEN COALESCE(q.fecha_vencimiento, q.fecha) >= ?
          AND (q.monto - COALESCE(q.monto_pagado, 0)) > 0.001
          THEN 1 ELSE 0 END), 0) AS cuotas_por_vencer
      FROM cuota q
      WHERE q.id_tipo_cuota = ? AND LOWER(q.estado) != 'anulado'
    ''',
      [hoy, hoy, hoy, idTipoCuota],
    );
    final montoVencido =
        (vencimiento.first['monto_vencido'] as num?)?.toDouble() ?? 0.0;
    final cuotasVencidas =
        (vencimiento.first['cuotas_vencidas'] as num?)?.toInt() ?? 0;
    final cuotasPorVencer =
        (vencimiento.first['cuotas_por_vencer'] as num?)?.toInt() ?? 0;

    // 4. Pagos del tipo de cuota (cantidad, ticket promedio, total hoy).
    final pagosRes = await db.rawQuery(
      '''
      SELECT
        COUNT(p.id_pago) AS cantidad,
        COALESCE(SUM(p.monto), 0) AS total,
        COALESCE(SUM(CASE WHEN p.fecha = ? THEN p.monto ELSE 0 END), 0) AS hoy
      FROM pago p
      JOIN cuota q ON q.id_cuota = p.id_cuota
      WHERE q.id_tipo_cuota = ?
    ''',
      [hoy, idTipoCuota],
    );
    final cantidadPagos = (pagosRes.first['cantidad'] as num?)?.toInt() ?? 0;
    final totalPagos = (pagosRes.first['total'] as num?)?.toDouble() ?? 0.0;
    final recaudadoHoy = (pagosRes.first['hoy'] as num?)?.toDouble() ?? 0.0;

    // 5. Avance por fecha / periodo del cronograma.
    final cronograma = await db.rawQuery(
      '''
      SELECT
        COALESCE(q.fecha_vencimiento, q.fecha) AS fecha,
        COUNT(*) AS cuotas,
        COUNT(DISTINCT q.id_conductor) AS conductores,
        COALESCE(SUM(q.monto), 0) AS esperado,
        COALESCE(SUM(COALESCE(q.monto_pagado, 0)), 0) AS recaudado,
        COALESCE(SUM(
          CASE WHEN q.monto > 0
            AND COALESCE(q.monto_pagado, 0) >= (q.monto - 0.001)
            THEN 1 ELSE 0 END
        ), 0) AS pagadas,
        COALESCE(SUM(
          CASE WHEN (q.monto - COALESCE(q.monto_pagado, 0)) > 0.001
            THEN 1 ELSE 0 END
        ), 0) AS pendientes
      FROM cuota q
      WHERE q.id_tipo_cuota = ? AND LOWER(q.estado) != 'anulado'
      GROUP BY COALESCE(q.fecha_vencimiento, q.fecha)
      ORDER BY fecha ASC
    ''',
      [idTipoCuota],
    );

    // 6. Serie de los últimos 6 meses para esta cuota.
    final ahora = DateTime.now();
    final inicioSerie = DateTime(ahora.year, ahora.month - 5, 1);
    final inicioSerieStr = inicioSerie.toIso8601String().substring(0, 10);
    final serieRaw = await db.rawQuery(
      '''
      SELECT
        SUBSTR(p.fecha, 1, 7) AS mes,
        COALESCE(SUM(p.monto), 0) AS total,
        COUNT(p.id_pago) AS pagos
      FROM pago p
      JOIN cuota q ON q.id_cuota = p.id_cuota
      WHERE q.id_tipo_cuota = ? AND p.fecha >= ?
      GROUP BY SUBSTR(p.fecha, 1, 7)
      ORDER BY mes ASC
    ''',
      [idTipoCuota, inicioSerieStr],
    );
    final porMes = <String, Map<String, dynamic>>{
      for (final r in serieRaw) r['mes'].toString(): r,
    };
    final serieMensual = <Map<String, dynamic>>[];
    for (var i = 0; i < 6; i++) {
      final fecha = DateTime(ahora.year, ahora.month - 5 + i, 1);
      final clave = '${fecha.year}-${fecha.month.toString().padLeft(2, '0')}';
      final fila = porMes[clave];
      serieMensual.add({
        'mes': clave,
        'total': (fila?['total'] as num?)?.toDouble() ?? 0.0,
        'pagos': (fila?['pagos'] as num?)?.toInt() ?? 0,
      });
    }

    // 7. Recaudación por método de pago (total en Bs., pagos y conductores únicos por método).
    final porMetodo = await db.rawQuery(
      '''
      SELECT
        LOWER(COALESCE(p.metodo, 'efectivo')) AS metodo,
        COALESCE(SUM(p.monto), 0) AS total,
        COUNT(p.id_pago) AS pagos,
        COUNT(DISTINCT q.id_conductor) AS personas
      FROM pago p
      JOIN cuota q ON q.id_cuota = p.id_cuota
      WHERE q.id_tipo_cuota = ?
      GROUP BY LOWER(COALESCE(p.metodo, 'efectivo'))
      ORDER BY total DESC
    ''',
      [idTipoCuota],
    );

    // 8. Top 5 deudores de esta cuota (solo cuotas vencidas o que vencen hoy).
    final topDeudores = await db.rawQuery(
      '''
      SELECT
        c.id_conductor,
        c.nombre AS conductor_nombre,
        c.ci AS conductor_ci,
        c.foto AS conductor_foto,
        SUM(q.monto - COALESCE(q.monto_pagado, 0)) AS deuda_total,
        COUNT(q.id_cuota) AS cantidad_cuotas
      FROM cuota q
      JOIN conductor c ON c.id_conductor = q.id_conductor
      WHERE q.id_tipo_cuota = ?
        AND LOWER(q.estado) IN ('pendiente', 'parcial')
        AND (q.monto - COALESCE(q.monto_pagado, 0)) > 0.001
        AND (
          q.fecha_vencimiento IS NULL
          OR TRIM(q.fecha_vencimiento) = ''
          OR SUBSTR(TRIM(q.fecha_vencimiento), 1, 10) <= ?
        )
      GROUP BY c.id_conductor, c.nombre, c.ci, c.foto
      ORDER BY deuda_total DESC
      LIMIT 5
    ''',
      [idTipoCuota, hoy],
    );

    // 9. Pagos recientes de esta cuota.
    final ultimosPagos = await db.rawQuery(
      '''
      SELECT
        p.id_pago,
        p.monto,
        p.fecha,
        p.metodo,
        p.nro_recibo,
        c.nombre AS conductor_nombre,
        COALESCE(q.concepto, t.nombre) AS concepto
      FROM pago p
      JOIN cuota q ON q.id_cuota = p.id_cuota
      JOIN conductor c ON c.id_conductor = q.id_conductor
      JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
      WHERE q.id_tipo_cuota = ?
      ORDER BY p.fecha DESC, p.created_at DESC
      LIMIT 30
    ''',
      [idTipoCuota],
    );

    return {
      'id_tipo_cuota': idTipoCuota,
      'nombre': info['nombre'],
      'descripcion': info['descripcion'],
      'categoria': info['categoria'],
      'monto_sugerido': info['monto_sugerido'],
      'es_fijo': info['es_fijo'],
      'meta': meta,
      'recaudado': recaudado,
      'pendiente': pendiente,
      'porcentaje': meta > 0 ? (recaudado / meta) * 100 : 0.0,
      'total_cuotas': totalCuotas,
      'conductores': conductores,
      'al_dia': alDia,
      'deben': deben,
      'pagadas': pagadas,
      'parciales': parciales,
      'pendientes': pendientes,
      'monto_vencido': montoVencido,
      'cuotas_vencidas': cuotasVencidas,
      'cuotas_por_vencer': cuotasPorVencer,
      'cantidad_pagos': cantidadPagos,
      'ticket_promedio': cantidadPagos > 0 ? totalPagos / cantidadPagos : 0.0,
      'recaudado_hoy': recaudadoHoy,
      'cronograma': cronograma,
      'serie_mensual': serieMensual,
      'por_metodo': porMetodo,
      'top_deudores': topDeudores,
      'ultimos_pagos': ultimosPagos,
    };
  }

  // ---------------------------------------------------------------------------
  // 9. ANULACIÓN DE CUOTA (SOLO SUPERADMIN O TESORERO)
  // ---------------------------------------------------------------------------
  Future<void> anularCuota({
    required String idCuota,
    required String motivo,
    required String idUsuario,
  }) async {
    final db = await _dh.database;
    final res = await db.query(
      'cuota',
      where: 'id_cuota = ?',
      whereArgs: [idCuota],
      limit: 1,
    );
    if (res.isEmpty) throw Exception('Cuota no encontrada.');

    final cuota = res.first;
    final pagado = (cuota['monto_pagado'] as num?)?.toDouble() ?? 0.0;
    if (pagado > 0) {
      throw Exception(
        'No es posible anular una cuota con pagos ya registrados (Bs. ${pagado.toStringAsFixed(2)}).',
      );
    }

    final now = _nowIso();
    await db.update(
      'cuota',
      {
        'estado': 'anulado',
        'motivo_anulacion': motivo.trim(),
        'updated_at': now,
        'sincronizado': 0,
      },
      where: 'id_cuota = ?',
      whereArgs: [idCuota],
    );
  }

  /// Genera un nombre único para `tipo_cuota` evitando colisiones con la restricción UNIQUE.
  Future<String> _generarNombreUnicoTipoCuota(
    DatabaseExecutor txn,
    String nombreBase,
    String fecha,
  ) async {
    final limpio = nombreBase.trim();
    final existeBase = await txn.query(
      'tipo_cuota',
      columns: ['id_tipo_cuota'],
      where: 'LOWER(nombre) = ?',
      whereArgs: [limpio.toLowerCase()],
      limit: 1,
    );
    if (existeBase.isEmpty) return limpio;

    final fechaCorta = fecha.trim().length >= 10
        ? fecha.trim().substring(0, 10)
        : fecha.trim();
    if (fechaCorta.isNotEmpty) {
      final conFecha = '$limpio ($fechaCorta)';
      final existeFecha = await txn.query(
        'tipo_cuota',
        columns: ['id_tipo_cuota'],
        where: 'LOWER(nombre) = ?',
        whereArgs: [conFecha.toLowerCase()],
        limit: 1,
      );
      if (existeFecha.isEmpty) return conFecha;
    }

    int seq = 2;
    while (true) {
      final candidato = fechaCorta.isNotEmpty
          ? '$limpio ($fechaCorta) #$seq'
          : '$limpio #$seq';
      final existe = await txn.query(
        'tipo_cuota',
        columns: ['id_tipo_cuota'],
        where: 'LOWER(nombre) = ?',
        whereArgs: [candidato.toLowerCase()],
        limit: 1,
      );
      if (existe.isEmpty) return candidato;
      seq++;
    }
  }

  // ---------------------------------------------------------------------------
  // 10. REUNIONES (CERRAR Y GENERAR MULTAS POR FALTA)
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> cerrarReunion(
    String idReunion,
    String idUsuario,
  ) async {
    final db = await _dh.database;
    final now = _nowIso();
    final fechaHoy = now.substring(0, 10);

    final resultado = await db.transaction<Map<String, dynamic>>((txn) async {
      final reunionRes = await txn.query(
        'reunion',
        where: 'id_reunion = ?',
        whereArgs: [idReunion],
        limit: 1,
      );
      if (reunionRes.isEmpty) throw Exception('Reunión no encontrada.');

      final reunion = reunionRes.first;
      if (reunion['estado']?.toString().toLowerCase() == 'cerrada') {
        throw Exception(
          'La reunión ya se encuentra cerrada y sus multas fueron generadas.',
        );
      }

      final montoMulta = (reunion['monto_multa'] as num?)?.toDouble() ?? 50.0;
      final tema = reunion['tema']?.toString() ?? 'Reunión Ordinaria';
      final fecha = reunion['fecha']?.toString() ?? fechaHoy;

      // Obtener asistencias marcadas como falta
      final faltas = await txn.query(
        'asistencia_reunion',
        where: 'id_reunion = ? AND LOWER(estado) = ?',
        whereArgs: [idReunion, 'falta'],
      );

      String? idTipoCuota;
      if (faltas.isNotEmpty) {
        idTipoCuota = _uuid.v4();
        final nombreTipo = await _generarNombreUnicoTipoCuota(
          txn,
          'Multa: $tema',
          fecha,
        );
        final descTipo =
            'Multas por falta a la asamblea "$tema" ($fecha). Sanción individual: Bs. ${montoMulta.toStringAsFixed(2)}';

        await txn.insert('tipo_cuota', {
          'id_tipo_cuota': idTipoCuota,
          'nombre': nombreTipo,
          'descripcion': descTipo,
          'categoria': 'multa',
          'monto_sugerido': montoMulta,
          'activo': 1,
          'es_fijo': 1,
          'created_at': now,
          'updated_at': now,
          'sincronizado': 0,
        });

        final batch = txn.batch();
        for (final f in faltas) {
          batch.insert('cuota', {
            'id_cuota': _uuid.v4(),
            'id_conductor': f['id_conductor'],
            'id_tipo_cuota': idTipoCuota,
            'monto': montoMulta,
            'monto_pagado': 0.0,
            'fecha': fecha,
            'concepto': 'Multa por falta a reunión: $tema',
            'registrado_por': idUsuario,
            'estado': 'pendiente',
            'id_reunion': idReunion,
            'created_at': now,
            'updated_at': now,
            'sincronizado': 0,
          });
        }
        await batch.commit(noResult: true);
      }

      // Marcar reunión como cerrada
      await txn.update(
        'reunion',
        {
          'estado': 'cerrada',
          'cerrada_en': now,
          'updated_at': now,
          'sincronizado': 0,
        },
        where: 'id_reunion = ?',
        whereArgs: [idReunion],
      );

      return {
        'id_reunion': idReunion,
        'id_tipo_cuota': idTipoCuota,
        'multas_generadas': faltas.length,
        'monto_multa': montoMulta,
        'total_multas_bs': montoMulta * faltas.length,
      };
    });
    SupabaseSyncService.instance.notificarCambioLocal();
    return resultado;
  }

  /// Si una reunión ya está cerrada con faltas pero no tiene su `tipo_cuota` / `cuota`
  /// de multas registradas en Cuotas, las genera automáticamente para poder cobrarlas.
  Future<Map<String, dynamic>?> asegurarMultasDeReunionCerrada(
    String idReunion,
    String idUsuario,
  ) async {
    final db = await _dh.database;
    final now = _nowIso();
    final fechaHoy = now.substring(0, 10);

    bool generoNuevas = false;
    final resultado = await db.transaction<Map<String, dynamic>?>((txn) async {
      final reunionRes = await txn.query(
        'reunion',
        where: 'id_reunion = ?',
        whereArgs: [idReunion],
        limit: 1,
      );
      if (reunionRes.isEmpty) return null;
      final reunion = reunionRes.first;
      final montoMulta = (reunion['monto_multa'] as num?)?.toDouble() ?? 50.0;
      final tema = reunion['tema']?.toString() ?? 'Reunión Ordinaria';
      final fecha = reunion['fecha']?.toString() ?? fechaHoy;

      // Si ya existen cuotas vinculadas a esta reunión, devolver su tipo_cuota
      final existentes = await txn.rawQuery(
        '''
        SELECT t.*
        FROM tipo_cuota t
        JOIN cuota q ON q.id_tipo_cuota = t.id_tipo_cuota
        WHERE q.id_reunion = ?
        LIMIT 1
        ''',
        [idReunion],
      );
      if (existentes.isNotEmpty) {
        final t = Map<String, dynamic>.from(existentes.first);
        if ((t['activo'] as num?)?.toInt() != 1) {
          await txn.update(
            'tipo_cuota',
            {'activo': 1, 'updated_at': now, 'sincronizado': 0},
            where: 'id_tipo_cuota = ?',
            whereArgs: [t['id_tipo_cuota']],
          );
          t['activo'] = 1;
          generoNuevas = true;
        }
        return t;
      }

      // Buscar conductores con falta en esa reunión
      final faltas = await txn.query(
        'asistencia_reunion',
        where: 'id_reunion = ? AND LOWER(estado) = ?',
        whereArgs: [idReunion, 'falta'],
      );
      if (faltas.isEmpty) return null;

      final idTipoCuota = _uuid.v4();
      final nombreTipo = await _generarNombreUnicoTipoCuota(
        txn,
        'Multa: $tema',
        fecha,
      );
      final descTipo =
          'Multas por falta a la asamblea "$tema" ($fecha). Sanción individual: Bs. ${montoMulta.toStringAsFixed(2)}';

      final tipoRow = <String, dynamic>{
        'id_tipo_cuota': idTipoCuota,
        'nombre': nombreTipo,
        'descripcion': descTipo,
        'categoria': 'multa',
        'monto_sugerido': montoMulta,
        'activo': 1,
        'es_fijo': 1,
        'created_at': now,
        'updated_at': now,
        'sincronizado': 0,
      };
      await txn.insert('tipo_cuota', tipoRow);

      final batch = txn.batch();
      for (final f in faltas) {
        batch.insert('cuota', {
          'id_cuota': _uuid.v4(),
          'id_conductor': f['id_conductor'],
          'id_tipo_cuota': idTipoCuota,
          'monto': montoMulta,
          'monto_pagado': 0.0,
          'fecha': fecha,
          'concepto': 'Multa por falta a reunión: $tema',
          'registrado_por': idUsuario,
          'estado': 'pendiente',
          'id_reunion': idReunion,
          'created_at': now,
          'updated_at': now,
          'sincronizado': 0,
        });
      }
      await batch.commit(noResult: true);
      generoNuevas = true;
      return tipoRow;
    });

    if (generoNuevas) {
      SupabaseSyncService.instance.notificarCambioLocal();
    }
    return resultado;
  }

  /// Lista todas las reuniones con el conteo de asistentes, faltas y el id_tipo_cuota generado si fue cerrada.
  Future<List<Map<String, dynamic>>> listarReuniones() async {
    final db = await _dh.database;
    return db.rawQuery('''
      SELECT 
        r.*,
        COUNT(ar.id_asistencia_reunion) AS total_asistentes,
        SUM(CASE WHEN LOWER(ar.estado) = 'presente' THEN 1 ELSE 0 END) AS presentes,
        SUM(CASE WHEN LOWER(ar.estado) = 'falta' THEN 1 ELSE 0 END) AS faltas,
        SUM(CASE WHEN LOWER(ar.estado) = 'licencia' THEN 1 ELSE 0 END) AS licencias,
        (SELECT q.id_tipo_cuota FROM cuota q WHERE q.id_reunion = r.id_reunion LIMIT 1) AS id_tipo_cuota
      FROM reunion r
      LEFT JOIN asistencia_reunion ar ON ar.id_reunion = r.id_reunion
      GROUP BY r.id_reunion
      ORDER BY r.fecha DESC, r.created_at DESC
    ''');
  }

  /// Crea una nueva reunión y asigna a todos los conductores activos como asistentes.
  Future<String> crearReunion({
    required String tema,
    required String fecha,
    double montoMulta = 50.0,
    String estadoInicial = 'presente',
  }) async {
    final db = await _dh.database;
    final idReunion = _uuid.v4();
    final now = _nowIso();

    return await db.transaction<String>((txn) async {
      await txn.insert('reunion', {
        'id_reunion': idReunion,
        'fecha': fecha,
        'tema': tema.trim(),
        'monto_multa': montoMulta,
        'estado': 'pendiente',
        'created_at': now,
        'updated_at': now,
        'sincronizado': 0,
      });

      final conductores = await txn.rawQuery('''
        SELECT id_conductor 
        FROM conductor 
        WHERE LOWER(estado) = 'activo'
        ORDER BY nombre ASC
      ''');

      final batch = txn.batch();
      for (final c in conductores) {
        batch.insert('asistencia_reunion', {
          'id_asistencia_reunion': _uuid.v4(),
          'id_reunion': idReunion,
          'id_conductor': c['id_conductor'],
          'estado': estadoInicial.toLowerCase(),
          'created_at': now,
          'updated_at': now,
          'sincronizado': 0,
        });
      }
      await batch.commit(noResult: true);

      return idReunion;
    });
  }

  /// Obtiene la lista de asistencia de una reunión con datos del conductor.
  Future<List<Map<String, dynamic>>> asistenciasDeReunion(
    String idReunion,
  ) async {
    final db = await _dh.database;
    return db.rawQuery(
      '''
      SELECT 
        ar.*,
        c.nombre AS conductor_nombre,
        c.ci AS conductor_ci,
        c.foto AS conductor_foto,
        c.telefono AS conductor_telefono
      FROM asistencia_reunion ar
      JOIN conductor c ON c.id_conductor = ar.id_conductor
      WHERE ar.id_reunion = ?
      ORDER BY c.nombre ASC
    ''',
      [idReunion],
    );
  }

  /// Actualiza el estado de asistencia de un chofer en una reunión (presente, falta, licencia).
  Future<void> actualizarAsistenciaReunion(
    String idAsistenciaReunion,
    String nuevoEstado,
  ) async {
    final db = await _dh.database;
    final now = _nowIso();
    await db.update(
      'asistencia_reunion',
      {
        'estado': nuevoEstado.toLowerCase(),
        'updated_at': now,
        'sincronizado': 0,
      },
      where: 'id_asistencia_reunion = ?',
      whereArgs: [idAsistenciaReunion],
    );
  }

  /// Marca masivamente a todos los conductores de una reunión con el mismo estado ('presente', 'falta' o 'licencia').
  Future<void> marcarTodosAsistenciaReunion(
    String idReunion,
    String nuevoEstado,
  ) async {
    final db = await _dh.database;
    final now = _nowIso();
    await db.update(
      'asistencia_reunion',
      {
        'estado': nuevoEstado.toLowerCase(),
        'updated_at': now,
        'sincronizado': 0,
      },
      where: 'id_reunion = ?',
      whereArgs: [idReunion],
    );
  }

  /// Elimina una reunión y sus registros de asistencia. Si generó cuotas asociadas, las elimina limpiamente.
  Future<void> eliminarReunion(String idReunion) async {
    final db = await _dh.database;
    await db.transaction((txn) async {
      final cuotas = await txn.query(
        'cuota',
        columns: ['id_tipo_cuota'],
        where: 'id_reunion = ?',
        whereArgs: [idReunion],
        limit: 1,
      );
      if (cuotas.isNotEmpty) {
        final idTipoCuota = cuotas.first['id_tipo_cuota'] as String?;
        if (idTipoCuota != null) {
          await txn.delete(
            'cuota',
            where: 'id_tipo_cuota = ?',
            whereArgs: [idTipoCuota],
          );
          await txn.delete(
            'tipo_cuota',
            where: 'id_tipo_cuota = ?',
            whereArgs: [idTipoCuota],
          );
        }
      }
      await txn.delete(
        'asistencia_reunion',
        where: 'id_reunion = ?',
        whereArgs: [idReunion],
      );
      await txn.delete(
        'reunion',
        where: 'id_reunion = ?',
        whereArgs: [idReunion],
      );
    });
  }

  // ---------------------------------------------------------------------------
  // 11. PASANACO (GESTIÓN COMPLETA: DOBLE FECHA, SORTEO TRANSPARENTE Y RONDAS)
  // ---------------------------------------------------------------------------

  /// Calcula las dos fechas de cada ronda del Pasanaco:
  /// - `fecha_limite_pago`: Hasta qué día pagan su cuota todos los participantes.
  /// - `fecha_entrega_programada`: Qué día recoge el pozo el conductor beneficiario
  ///   (`diasMargenEntrega` días después de la fecha límite de pago).
  static List<Map<String, DateTime>> calcularFechasRondasPasanaco({
    required DateTime fechaPrimerPago,
    required int diasMargenEntrega,
    required String periodicidad,
    required int totalRondas,
    int? diaMesObjetivo,
    bool esFinDeMes = false,
  }) {
    final base = DateTime(
      fechaPrimerPago.year,
      fechaPrimerPago.month,
      fechaPrimerPago.day,
    );
    final margen = diasMargenEntrega < 1 ? 1 : diasMargenEntrega;
    final per = periodicidad.toLowerCase().trim();
    final resultado = <Map<String, DateTime>>[];

    for (int i = 0; i < totalRondas; i++) {
      DateTime fechaPago;
      if (per == 'mensual') {
        final targetMonth = base.month + i;
        final year = base.year + ((targetMonth - 1) ~/ 12);
        final month = ((targetMonth - 1) % 12) + 1;
        final maxDay = DateTime(year, month + 1, 0).day;
        final int day;
        if (esFinDeMes) {
          day = maxDay;
        } else {
          final deseado = diaMesObjetivo ?? base.day;
          day = deseado > maxDay ? maxDay : deseado;
        }
        fechaPago = DateTime(year, month, day);
      } else if (per == 'quincenal') {
        fechaPago = base.add(Duration(days: 15 * i));
      } else {
        // semanal por defecto
        fechaPago = base.add(Duration(days: 7 * i));
      }
      final fechaEntrega = fechaPago.add(Duration(days: margen));
      resultado.add({
        'fecha_limite_pago': fechaPago,
        'fecha_entrega_programada': fechaEntrega,
      });
    }
    return resultado;
  }

  static String _fmtIsoDate(DateTime d) {
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  static String _fmtShortDate(DateTime d) {
    return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
  }

  Future<List<Map<String, dynamic>>> listarPasanacos() async {
    final db = await _dh.database;
    return db.rawQuery('''
      SELECT 
        p.*,
        COUNT(DISTINCT pp.id_conductor) AS cantidad_participantes,
        COUNT(DISTINCT CASE WHEN pp.numero_turno > 0 THEN pp.id_conductor END) AS turnos_asignados,
        COUNT(DISTINCT rp.id_ronda) AS total_rondas,
        COALESCE(SUM(CASE WHEN LOWER(rp.estado) = 'entregada' THEN 1 ELSE 0 END), 0) AS rondas_entregadas
      FROM pasanaco p
      LEFT JOIN participante_pasanaco pp ON pp.id_pasanaco = p.id_pasanaco
      LEFT JOIN ronda_pasanaco rp ON rp.id_pasanaco = p.id_pasanaco
      GROUP BY p.id_pasanaco
      ORDER BY p.created_at DESC, p.fecha_inicio DESC
    ''');
  }

  Future<Map<String, dynamic>?> obtenerPasanacoPorId(String idPasanaco) async {
    final db = await _dh.database;
    final rows = await db.query(
      'pasanaco',
      where: 'id_pasanaco = ?',
      whereArgs: [idPasanaco],
      limit: 1,
    );
    return rows.isNotEmpty ? rows.first : null;
  }

  Future<Map<String, dynamic>?> obtenerPasanacoPorTipoCuota(
    String idTipoCuota,
  ) async {
    final db = await _dh.database;
    final direct = await db.query(
      'pasanaco',
      where: 'id_tipo_cuota = ?',
      whereArgs: [idTipoCuota],
      limit: 1,
    );
    if (direct.isNotEmpty) return direct.first;

    final viaRonda = await db.rawQuery(
      '''
      SELECT p.*
      FROM pasanaco p
      JOIN ronda_pasanaco rp ON rp.id_pasanaco = p.id_pasanaco
      JOIN cuota q ON q.id_ronda = rp.id_ronda
      WHERE q.id_tipo_cuota = ?
      LIMIT 1
    ''',
      [idTipoCuota],
    );
    return viaRonda.isNotEmpty ? viaRonda.first : null;
  }

  Future<String> crearPasanaco({
    required String nombre,
    required double montoAporte,
    String periodicidad = 'semanal',
    required String fechaInicio,
    int diasMargenEntrega = 2,
    int? diaMesCobro,
    bool esFinDeMes = false,
    required List<String> idsConductores,
  }) async {
    final db = await _dh.database;
    await _dh.asegurarColumnasPasanaco(db);
    final idPasanaco = _uuid.v4();
    final now = _nowIso();
    final margenSeguro = diasMargenEntrega < 1 ? 1 : diasMargenEntrega;

    return await db.transaction<String>((txn) async {
      await txn.insert('pasanaco', {
        'id_pasanaco': idPasanaco,
        'nombre': nombre.trim(),
        'monto_aporte': montoAporte,
        'periodicidad': periodicidad,
        'fecha_inicio': fechaInicio,
        'dias_margen_entrega': margenSeguro,
        'dia_mes_cobro': diaMesCobro,
        'es_fin_de_mes': esFinDeMes ? 1 : 0,
        'sorteo_confirmado': 0,
        'estado': 'activo',
        'created_at': now,
        'updated_at': now,
        'sincronizado': 0,
      });

      // Crear participantes inicialmente con numero_turno = 0 (pendiente de sorteo)
      final batch = txn.batch();
      for (int i = 0; i < idsConductores.length; i++) {
        batch.insert('participante_pasanaco', {
          'id_participante': _uuid.v4(),
          'id_pasanaco': idPasanaco,
          'id_conductor': idsConductores[i],
          'numero_turno': 0,
          'created_at': now,
          'updated_at': now,
          'sincronizado': 0,
        });
      }
      await batch.commit(noResult: true);

      return idPasanaco;
    });
  }

  Future<List<Map<String, dynamic>>> participantesPasanaco(
    String idPasanaco,
  ) async {
    final db = await _dh.database;
    return db.rawQuery(
      '''
      SELECT 
        pp.*,
        c.nombre AS conductor_nombre,
        c.ci AS conductor_ci,
        c.foto AS conductor_foto,
        c.telefono AS conductor_telefono,
        c.numero_interno AS conductor_interno,
        c.grupo AS conductor_grupo
      FROM participante_pasanaco pp
      JOIN conductor c ON c.id_conductor = pp.id_conductor
      WHERE pp.id_pasanaco = ?
      ORDER BY 
        CASE WHEN pp.numero_turno > 0 THEN 0 ELSE 1 END ASC,
        pp.numero_turno ASC,
        c.numero_interno ASC,
        c.nombre ASC
    ''',
      [idPasanaco],
    );
  }

  /// Asigna el número de turno a un participante específico durante el sorteo en vivo.
  Future<void> asignarTurnoParticipantePasanaco({
    required String idParticipante,
    required int numeroTurno,
  }) async {
    final db = await _dh.database;
    await db.update(
      'participante_pasanaco',
      {
        'numero_turno': numeroTurno,
        'updated_at': _nowIso(),
        'sincronizado': 0,
      },
      where: 'id_participante = ?',
      whereArgs: [idParticipante],
    );
  }

  /// Reinicia los turnos a 0 (solo permitido antes de confirmar el acta de sorteo).
  Future<void> reiniciarSorteoPasanaco(String idPasanaco) async {
    final db = await _dh.database;
    final pList = await db.query(
      'pasanaco',
      where: 'id_pasanaco = ?',
      whereArgs: [idPasanaco],
      limit: 1,
    );
    if (pList.isNotEmpty &&
        ((pList.first['sorteo_confirmado'] as num?)?.toInt() ?? 0) == 1) {
      throw Exception('El acta de sorteo ya fue confirmada y bloqueada.');
    }
    await db.update(
      'participante_pasanaco',
      {
        'numero_turno': 0,
        'updated_at': _nowIso(),
        'sincronizado': 0,
      },
      where: 'id_pasanaco = ?',
      whereArgs: [idPasanaco],
    );
  }

  Future<void> sortearTurnosPasanaco(String idPasanaco) async {
    final db = await _dh.database;
    final participantes = await db.query(
      'participante_pasanaco',
      where: 'id_pasanaco = ?',
      whereArgs: [idPasanaco],
    );
    final listaModificable = List<Map<String, dynamic>>.from(participantes)
      ..shuffle();

    final now = _nowIso();
    final batch = db.batch();
    for (int i = 0; i < listaModificable.length; i++) {
      batch.update(
        'participante_pasanaco',
        {'numero_turno': i + 1, 'updated_at': now, 'sincronizado': 0},
        where: 'id_participante = ?',
        whereArgs: [listaModificable[i]['id_participante']],
      );
    }
    await batch.commit(noResult: true);
  }

  /// Confirma el Acta de Sorteo, bloquea el orden de los turnos y genera automáticamente
  /// el cronograma completo de todas las rondas con sus 2 fechas (Fecha Límite de Pago y
  /// Fecha de Entrega del Pozo) y las cuotas de aporte correspondientes.
  Future<void> confirmarSorteoYGenerarCronogramaPasanaco({
    required String idPasanaco,
    required String metodoSorteo,
    required String idUsuario,
  }) async {
    final db = await _dh.database;
    final now = _nowIso();
    final fechaHoy = now.substring(0, 10);

    await db.transaction((txn) async {
      final pList = await txn.query(
        'pasanaco',
        where: 'id_pasanaco = ?',
        whereArgs: [idPasanaco],
        limit: 1,
      );
      if (pList.isEmpty) {
        throw Exception('El pasanaco no existe.');
      }
      final pasanaco = pList.first;
      final yaConfirmado =
          ((pasanaco['sorteo_confirmado'] as num?)?.toInt() ?? 0) == 1;
      if (yaConfirmado) {
        return;
      }

      final participantes = await txn.rawQuery(
        '''
        SELECT pp.*, c.nombre AS conductor_nombre
        FROM participante_pasanaco pp
        JOIN conductor c ON c.id_conductor = pp.id_conductor
        WHERE pp.id_pasanaco = ?
        ORDER BY pp.numero_turno ASC, c.nombre ASC
      ''',
        [idPasanaco],
      );

      if (participantes.isEmpty) {
        throw Exception('No hay participantes registrados en este pasanaco.');
      }

      // Verificar que todos tengan turno del 1 al N
      for (final p in participantes) {
        final turno = (p['numero_turno'] as num?)?.toInt() ?? 0;
        if (turno <= 0) {
          throw Exception(
            'Aún faltan conductores por recibir su número de turno en el sorteo.',
          );
        }
      }

      final nombrePasanaco =
          pasanaco['nombre']?.toString().trim() ?? 'Pasanaku';
      final montoAporte = (pasanaco['monto_aporte'] as num).toDouble();
      final periodicidad =
          pasanaco['periodicidad']?.toString() ?? 'semanal';
      final fechaInicioStr =
          pasanaco['fecha_inicio']?.toString() ?? fechaHoy;
      final diasMargen =
          (pasanaco['dias_margen_entrega'] as num?)?.toInt() ?? 2;
      final totalParticipantes = participantes.length;
      final pozoPorRonda = montoAporte * totalParticipantes;

      final fechaBase = DateTime.tryParse(fechaInicioStr) ?? DateTime.now();
      final fechasRondas = calcularFechasRondasPasanaco(
        fechaPrimerPago: fechaBase,
        diasMargenEntrega: diasMargen,
        periodicidad: periodicidad,
        totalRondas: totalParticipantes,
        diaMesObjetivo: (pasanaco['dia_mes_cobro'] as num?)?.toInt(),
        esFinDeMes: (pasanaco['es_fin_de_mes'] as num?)?.toInt() == 1,
      );

      // Crear o recuperar el tipo_cuota específico de este Pasanaku
      String idTipoCuota = pasanaco['id_tipo_cuota']?.toString() ?? '';
      if (idTipoCuota.isEmpty) {
        idTipoCuota = _uuid.v4();
        String nombreTipo = nombrePasanaco;
        final dup = await txn.query(
          'tipo_cuota',
          where: 'LOWER(nombre) = ?',
          whereArgs: [nombreTipo.toLowerCase()],
          limit: 1,
        );
        if (dup.isNotEmpty) {
          nombreTipo = '$nombrePasanaco (${fechaHoy.substring(5)})';
        }
        await txn.insert('tipo_cuota', {
          'id_tipo_cuota': idTipoCuota,
          'nombre': nombreTipo,
          'descripcion':
              'Fondo rotativo $periodicidad · Aporte: Bs. ${montoAporte.toStringAsFixed(0)} · Pozo por turno: Bs. ${pozoPorRonda.toStringAsFixed(0)} ($totalParticipantes participantes)',
          'categoria': 'pasanaco',
          'monto_sugerido': montoAporte,
          'activo': 1,
          'es_fijo': 1,
          'created_at': now,
          'updated_at': now,
          'sincronizado': 0,
        });
      }

      // Actualizar cabecera del pasanaco
      await txn.update(
        'pasanaco',
        {
          'sorteo_confirmado': 1,
          'metodo_sorteo': metodoSorteo,
          'fecha_sorteo': now,
          'id_tipo_cuota': idTipoCuota,
          'updated_at': now,
          'sincronizado': 0,
        },
        where: 'id_pasanaco = ?',
        whereArgs: [idPasanaco],
      );

      // Si no se habían generado rondas aún, generar todas las rondas y sus cuotas de aporte
      final rondasExistentes = await txn.query(
        'ronda_pasanaco',
        where: 'id_pasanaco = ?',
        whereArgs: [idPasanaco],
      );

      if (rondasExistentes.isEmpty) {
        final batch = txn.batch();
        for (int i = 0; i < totalParticipantes; i++) {
          final nroRonda = i + 1;
          final ben = participantes[i];
          final idBeneficiario = ben['id_conductor']?.toString() ?? '';
          final nombreBeneficiario =
              ben['conductor_nombre']?.toString() ?? 'Conductor';

          final fPago = fechasRondas[i]['fecha_limite_pago']!;
          final fEntrega = fechasRondas[i]['fecha_entrega_programada']!;
          final fPagoStr = _fmtIsoDate(fPago);
          final fEntregaStr = _fmtIsoDate(fEntrega);
          final fEntregaCorta = _fmtShortDate(fEntrega);

          final idRonda = _uuid.v4();
          batch.insert('ronda_pasanaco', {
            'id_ronda': idRonda,
            'id_pasanaco': idPasanaco,
            'numero_ronda': nroRonda,
            'id_conductor_beneficiario': idBeneficiario,
            'fecha_limite': fPagoStr,
            'fecha_entrega_programada': fEntregaStr,
            'monto_total': pozoPorRonda,
            'estado': 'pendiente',
            'created_at': now,
            'updated_at': now,
            'sincronizado': 0,
          });

          // Crear obligación de aporte de esta ronda para cada participante
          for (final p in participantes) {
            batch.insert('cuota', {
              'id_cuota': _uuid.v4(),
              'id_conductor': p['id_conductor'],
              'id_tipo_cuota': idTipoCuota,
              'monto': montoAporte,
              'monto_pagado': 0.0,
              'fecha': fechaHoy,
              'fecha_vencimiento': fPagoStr,
              'estado': 'pendiente',
              'concepto':
                  'Ronda #$nroRonda · Recoge: $nombreBeneficiario ($fEntregaCorta)',
              'id_ronda': idRonda,
              'registrado_por': idUsuario,
              'created_at': now,
              'updated_at': now,
              'sincronizado': 0,
            });
          }
        }
        await batch.commit(noResult: true);
      }
    });
  }

  /// Lista las rondas creadas de un pasanaco con el beneficiario y totales recaudados.
  Future<List<Map<String, dynamic>>> rondasDePasanaco(String idPasanaco) async {
    final db = await _dh.database;
    return db.rawQuery(
      '''
      SELECT 
        rp.*,
        c.nombre AS beneficiario_nombre,
        c.ci AS beneficiario_ci,
        c.foto AS beneficiario_foto,
        c.numero_interno AS beneficiario_interno,
        c.grupo AS beneficiario_grupo,
        COUNT(q.id_cuota) AS total_aportes_esperados,
        SUM(CASE WHEN LOWER(q.estado) = 'pagado' THEN 1 ELSE 0 END) AS aportes_pagados,
        SUM(CASE WHEN LOWER(q.estado) IN ('pendiente', 'parcial') THEN 1 ELSE 0 END) AS aportes_pendientes,
        COALESCE(SUM(q.monto_pagado), 0) AS total_recaudado
      FROM ronda_pasanaco rp
      JOIN conductor c ON c.id_conductor = rp.id_conductor_beneficiario
      LEFT JOIN cuota q ON q.id_ronda = rp.id_ronda
      WHERE rp.id_pasanaco = ?
      GROUP BY rp.id_ronda
      ORDER BY rp.numero_ronda ASC
    ''',
      [idPasanaco],
    );
  }

  /// Genera la siguiente ronda del pasanaco y las obligaciones (cuotas) de aporte para cada participante.
  Future<String> generarSiguienteRondaPasanaco({
    required String idPasanaco,
    required String fechaLimite,
    String? fechaEntregaProgramada,
    required String idUsuario,
  }) async {
    final db = await _dh.database;
    final now = _nowIso();
    final fechaHoy = now.substring(0, 10);

    return await db.transaction<String>((txn) async {
      // 1. Obtener datos del pasanaco
      final pasanacos = await txn.query(
        'pasanaco',
        where: 'id_pasanaco = ?',
        whereArgs: [idPasanaco],
        limit: 1,
      );
      if (pasanacos.isEmpty) {
        throw Exception('El pasanaco no existe.');
      }
      final pasanaco = pasanacos.first;
      final montoAporte = (pasanaco['monto_aporte'] as num).toDouble();
      final nombrePasanaco = pasanaco['nombre']?.toString() ?? 'Pasanaco';
      final diasMargen =
          (pasanaco['dias_margen_entrega'] as num?)?.toInt() ?? 2;

      // 2. Participantes ordenados por número de turno
      final participantes = await txn.rawQuery(
        '''
        SELECT pp.*, c.nombre AS conductor_nombre
        FROM participante_pasanaco pp
        JOIN conductor c ON c.id_conductor = pp.id_conductor
        WHERE pp.id_pasanaco = ?
        ORDER BY pp.numero_turno ASC
      ''',
        [idPasanaco],
      );

      if (participantes.isEmpty) {
        throw Exception('El pasanaco no tiene participantes registrados.');
      }

      // 3. Determinar número de la siguiente ronda
      final ultimasRondas = await txn.rawQuery(
        '''
        SELECT MAX(numero_ronda) AS max_ronda 
        FROM ronda_pasanaco 
        WHERE id_pasanaco = ?
      ''',
        [idPasanaco],
      );

      final int maxRonda =
          (ultimasRondas.first['max_ronda'] as num?)?.toInt() ?? 0;
      final int siguienteNumero = maxRonda + 1;

      if (siguienteNumero > participantes.length) {
        throw Exception(
          'Ya se han generado todas las rondas ($maxRonda de ${participantes.length}) para este pasanaco.',
        );
      }

      // Beneficiario correspondiente al turno de esta ronda
      final beneficiario = participantes[siguienteNumero - 1];
      final idBeneficiario = beneficiario['id_conductor']?.toString() ?? '';
      final nombreBeneficiario =
          beneficiario['conductor_nombre']?.toString() ?? '';

      String fEntregaProg = fechaEntregaProgramada ?? '';
      if (fEntregaProg.isEmpty) {
        final fLim = DateTime.tryParse(fechaLimite) ?? DateTime.now();
        fEntregaProg = _fmtIsoDate(fLim.add(Duration(days: diasMargen)));
      }

      // 4. Obtener id_tipo_cuota para el Pasanaco
      String idTipoCuota = pasanaco['id_tipo_cuota']?.toString() ?? '';
      if (idTipoCuota.isEmpty) {
        final tipoCuotaRes = await txn.query(
          'tipo_cuota',
          where: 'nombre = ?',
          whereArgs: [nombrePasanaco],
          limit: 1,
        );
        if (tipoCuotaRes.isNotEmpty) {
          idTipoCuota = tipoCuotaRes.first['id_tipo_cuota']?.toString() ?? '';
        } else {
          idTipoCuota = _uuid.v4();
          await txn.insert('tipo_cuota', {
            'id_tipo_cuota': idTipoCuota,
            'nombre': nombrePasanaco,
            'categoria': 'pasanaco',
            'monto_sugerido': montoAporte,
            'activo': 1,
            'es_fijo': 1,
            'created_at': now,
            'updated_at': now,
            'sincronizado': 0,
          });
          await txn.update(
            'pasanaco',
            {'id_tipo_cuota': idTipoCuota},
            where: 'id_pasanaco = ?',
            whereArgs: [idPasanaco],
          );
        }
      }

      // 5. Crear la ronda
      final idRonda = _uuid.v4();
      final totalRonda = montoAporte * participantes.length;

      await txn.insert('ronda_pasanaco', {
        'id_ronda': idRonda,
        'id_pasanaco': idPasanaco,
        'numero_ronda': siguienteNumero,
        'id_conductor_beneficiario': idBeneficiario,
        'fecha_limite': fechaLimite,
        'fecha_entrega_programada': fEntregaProg,
        'monto_total': totalRonda,
        'estado': 'pendiente',
        'created_at': now,
        'updated_at': now,
        'sincronizado': 0,
      });

      // 6. Generar la cuota de aporte para CADA participante
      final batch = txn.batch();
      for (final p in participantes) {
        batch.insert('cuota', {
          'id_cuota': _uuid.v4(),
          'id_conductor': p['id_conductor'],
          'id_tipo_cuota': idTipoCuota,
          'monto': montoAporte,
          'monto_pagado': 0.0,
          'fecha': fechaHoy,
          'estado': 'pendiente',
          'concepto':
              'Ronda #$siguienteNumero · Recoge: $nombreBeneficiario',
          'fecha_vencimiento': fechaLimite,
          'id_ronda': idRonda,
          'registrado_por': idUsuario,
          'created_at': now,
          'updated_at': now,
          'sincronizado': 0,
        });
      }
      await batch.commit(noResult: true);

      return idRonda;
    });
  }

  /// Retorna las cuotas de aporte asociadas a una ronda específica de pasanaco,
  /// incluyendo los datos del último recibo emitido para ver comprobante.
  Future<List<Map<String, dynamic>>> aportesDeRonda(String idRonda) async {
    final db = await _dh.database;
    return db.rawQuery(
      '''
      SELECT 
        q.*,
        t.nombre AS tipo_nombre,
        c.nombre AS conductor_nombre,
        c.ci AS conductor_ci,
        c.foto AS conductor_foto,
        c.telefono AS conductor_telefono,
        c.numero_interno AS conductor_interno,
        c.grupo AS conductor_grupo,
        (q.monto - COALESCE(q.monto_pagado, 0)) AS saldo,
        (
          SELECT p.nro_recibo FROM pago p
          WHERE p.id_cuota = q.id_cuota
          ORDER BY p.created_at DESC LIMIT 1
        ) AS ultimo_nro_recibo,
        (
          SELECT p.metodo FROM pago p
          WHERE p.id_cuota = q.id_cuota
          ORDER BY p.created_at DESC LIMIT 1
        ) AS ultimo_metodo,
        (
          SELECT p.fecha FROM pago p
          WHERE p.id_cuota = q.id_cuota
          ORDER BY p.created_at DESC LIMIT 1
        ) AS ultima_fecha_pago,
        (
          SELECT p.observacion FROM pago p
          WHERE p.id_cuota = q.id_cuota
          ORDER BY p.created_at DESC LIMIT 1
        ) AS ultima_observacion
      FROM cuota q
      JOIN conductor c ON c.id_conductor = q.id_conductor
      LEFT JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
      WHERE q.id_ronda = ?
      ORDER BY
        CASE
          WHEN LOWER(COALESCE(q.estado, 'pendiente')) = 'pagado'
            OR (q.monto - COALESCE(q.monto_pagado, 0)) <= 0.001
          THEN 1
          ELSE 0
        END ASC,
        c.numero_interno ASC,
        c.nombre ASC
    ''',
      [idRonda],
    );
  }

  /// Marca una ronda como entregada al conductor beneficiario.
  Future<void> entregarRondaPasanaco(
    String idRonda, {
    String? observacion,
  }) async {
    final db = await _dh.database;
    final now = _nowIso();
    final fechaHoy = now.substring(0, 10);

    await db.transaction((txn) async {
      await txn.update(
        'ronda_pasanaco',
        {
          'estado': 'entregada',
          'fecha_entrega': fechaHoy,
          'observacion_entrega':
              (observacion != null && observacion.trim().isNotEmpty)
                  ? observacion.trim()
                  : null,
          'updated_at': now,
          'sincronizado': 0,
        },
        where: 'id_ronda = ?',
        whereArgs: [idRonda],
      );

      final ronda = (await txn.query(
        'ronda_pasanaco',
        where: 'id_ronda = ?',
        whereArgs: [idRonda],
      )).first;
      final idPasanaco = ronda['id_pasanaco'];

      final pendientes = await txn.rawQuery(
        '''
        SELECT COUNT(id_ronda) AS pendientes
        FROM ronda_pasanaco
        WHERE id_pasanaco = ? AND LOWER(estado) != 'entregada'
      ''',
        [idPasanaco],
      );

      final totalParticipantes =
          (await txn.rawQuery(
                '''
        SELECT COUNT(id_participante) AS total
        FROM participante_pasanaco
        WHERE id_pasanaco = ?
      ''',
                [idPasanaco],
              )).first['total']
              as int;

      final totalRondas =
          (await txn.rawQuery(
                '''
        SELECT COUNT(id_ronda) AS total
        FROM ronda_pasanaco
        WHERE id_pasanaco = ?
      ''',
                [idPasanaco],
              )).first['total']
              as int;

      final quedanPendientes = (pendientes.first['pendientes'] as int) > 0;
      if (!quedanPendientes && totalRondas >= totalParticipantes) {
        await txn.update(
          'pasanaco',
          {'estado': 'finalizado', 'updated_at': now},
          where: 'id_pasanaco = ?',
          whereArgs: [idPasanaco],
        );
      }
    });
  }

  /// Elimina un pasanaco junto con sus rondas, participantes, cuotas y pagos asociados.
  Future<void> eliminarPasanaco(String idPasanaco) async {
    final db = await _dh.database;
    await db.transaction((txn) async {
      final pList = await txn.query(
        'pasanaco',
        where: 'id_pasanaco = ?',
        whereArgs: [idPasanaco],
        limit: 1,
      );
      final idsTipoCuota = <String>{};
      if (pList.isNotEmpty) {
        final idTipo = pList.first['id_tipo_cuota']?.toString();
        if (idTipo != null && idTipo.isNotEmpty) {
          idsTipoCuota.add(idTipo);
        }
      }

      final rondas = await txn.query(
        'ronda_pasanaco',
        columns: ['id_ronda'],
        where: 'id_pasanaco = ?',
        whereArgs: [idPasanaco],
      );
      for (final r in rondas) {
        final idRonda = r['id_ronda']?.toString();
        if (idRonda != null) {
          final cuotasRonda = await txn.query(
            'cuota',
            columns: ['id_cuota', 'id_tipo_cuota'],
            where: 'id_ronda = ?',
            whereArgs: [idRonda],
          );
          for (final q in cuotasRonda) {
            final idTipo = q['id_tipo_cuota']?.toString();
            if (idTipo != null && idTipo.isNotEmpty) {
              idsTipoCuota.add(idTipo);
            }
            await txn.delete(
              'pago',
              where: 'id_cuota = ?',
              whereArgs: [q['id_cuota']],
            );
          }
          await txn.delete(
            'cuota',
            where: 'id_ronda = ?',
            whereArgs: [idRonda],
          );
        }
      }

      for (final idTipoCuota in idsTipoCuota) {
        final cuotasTipo = await txn.query(
          'cuota',
          columns: ['id_cuota'],
          where: 'id_tipo_cuota = ?',
          whereArgs: [idTipoCuota],
        );
        for (final q in cuotasTipo) {
          await txn.delete(
            'pago',
            where: 'id_cuota = ?',
            whereArgs: [q['id_cuota']],
          );
        }
        await txn.delete(
          'cuota',
          where: 'id_tipo_cuota = ?',
          whereArgs: [idTipoCuota],
        );
      }

      await txn.delete(
        'ronda_pasanaco',
        where: 'id_pasanaco = ?',
        whereArgs: [idPasanaco],
      );
      await txn.delete(
        'participante_pasanaco',
        where: 'id_pasanaco = ?',
        whereArgs: [idPasanaco],
      );
      await txn.delete(
        'pasanaco',
        where: 'id_pasanaco = ?',
        whereArgs: [idPasanaco],
      );

      for (final idTipoCuota in idsTipoCuota) {
        await txn.delete(
          'tipo_cuota',
          where: 'id_tipo_cuota = ?',
          whereArgs: [idTipoCuota],
        );
      }
    });
    SupabaseSyncService.instance.notificarCambioLocal();
  }

  // ---------------------------------------------------------------------------
  // 12. INFORME ECONÓMICO (VISTA E12)
  // ---------------------------------------------------------------------------
  Future<Map<String, dynamic>> informeEconomico({
    String? fechaDesde,
    String? fechaHasta,
  }) async {
    final db = await _dh.database;
    final condicionesPago = <String>[];
    final argsPago = <Object?>[];

    if (fechaDesde != null && fechaDesde.isNotEmpty) {
      condicionesPago.add('p.fecha >= ?');
      argsPago.add(fechaDesde);
    }
    if (fechaHasta != null && fechaHasta.isNotEmpty) {
      condicionesPago.add('p.fecha <= ?');
      argsPago.add(fechaHasta);
    }
    final wherePago = condicionesPago.isEmpty
        ? ''
        : 'WHERE ${condicionesPago.join(' AND ')}';

    // Recaudado por Tipo de Cuota
    final porTipo = await db.rawQuery('''
      SELECT 
        t.nombre AS tipo_nombre,
        COALESCE(SUM(p.monto), 0) AS total_recaudado,
        COUNT(p.id_pago) AS cantidad_pagos
      FROM tipo_cuota t
      LEFT JOIN cuota q ON q.id_tipo_cuota = t.id_tipo_cuota
      LEFT JOIN pago p ON p.id_cuota = q.id_cuota $wherePago
      GROUP BY t.id_tipo_cuota, t.nombre
      ORDER BY total_recaudado DESC
    ''');

    // Pendiente por Tipo de Cuota
    final pendientePorTipo = await db.rawQuery('''
      SELECT 
        t.nombre AS tipo_nombre,
        COALESCE(SUM(q.monto - COALESCE(q.monto_pagado, 0)), 0) AS total_pendiente
      FROM tipo_cuota t
      JOIN cuota q ON q.id_tipo_cuota = t.id_tipo_cuota
      WHERE LOWER(q.estado) IN ('pendiente', 'parcial')
        AND (q.monto - COALESCE(q.monto_pagado, 0)) > 0
      GROUP BY t.id_tipo_cuota, t.nombre
    ''');

    final mapaPendiente = <String, double>{};
    for (final r in pendientePorTipo) {
      mapaPendiente[r['tipo_nombre']?.toString() ?? ''] =
          (r['total_pendiente'] as num?)?.toDouble() ?? 0.0;
    }

    final listaComparativa = <Map<String, dynamic>>[];
    double granTotalRecaudado = 0.0;
    double granTotalPendiente = 0.0;

    for (final t in porTipo) {
      final tipo = t['tipo_nombre']?.toString() ?? '';
      final rec = (t['total_recaudado'] as num?)?.toDouble() ?? 0.0;
      final pend = mapaPendiente[tipo] ?? 0.0;
      granTotalRecaudado += rec;
      granTotalPendiente += pend;

      listaComparativa.add({
        'tipo_nombre': tipo,
        'recaudado': rec,
        'pendiente': pend,
        'total_comprometido': rec + pend,
      });
    }

    return {
      'fecha_desde': fechaDesde,
      'fecha_hasta': fechaHasta,
      'comparativa_tipos': listaComparativa,
      'gran_total_recaudado': granTotalRecaudado,
      'gran_total_pendiente': granTotalPendiente,
    };
  }

  // ===========================================================================
  // MÓDULO INFORMATIVO DE CUOTAS PARA CONDUCTORES Y SUPERVISORES
  // ===========================================================================

  /// Total que DEBE actualmente un conductor (cuotas atrasadas o multas inmediatas),
  /// además de separar claramente lo que **toca pagar hoy** (`vencen_hoy` / `monto_hoy`)
  /// y las cuotas futuras (`programadas`).
  Future<Map<String, dynamic>> resumenDeudaConductor(String idConductor) async {
    final db = await _dh.database;
    final hoy = DateTime.now().toIso8601String().substring(0, 10);
    // Condición SQL de deuda atrasada: sin fecha futura (multas) o fecha_vencimiento < hoy
    const condDeuda =
        "((fecha_vencimiento IS NULL OR TRIM(fecha_vencimiento) = '') OR SUBSTR(fecha_vencimiento, 1, 10) < ?)";
    const condHoy =
        "(fecha_vencimiento IS NOT NULL AND TRIM(fecha_vencimiento) != '' AND SUBSTR(fecha_vencimiento, 1, 10) = ?)";
    final res = await db.rawQuery('''
      SELECT COALESCE(SUM(CASE WHEN $condDeuda THEN (monto - monto_pagado) ELSE 0 END), 0) AS debe_total,
             COALESCE(SUM(CASE WHEN $condDeuda THEN 1 ELSE 0 END), 0) AS cuotas_pendientes,
             COALESCE(SUM(CASE WHEN fecha_vencimiento IS NOT NULL AND TRIM(fecha_vencimiento) != '' AND SUBSTR(fecha_vencimiento, 1, 10) < ? THEN 1 ELSE 0 END), 0) AS vencidas,
             COALESCE(SUM(CASE WHEN $condHoy THEN 1 ELSE 0 END), 0) AS vencen_hoy,
             COALESCE(SUM(CASE WHEN $condHoy THEN (monto - monto_pagado) ELSE 0 END), 0) AS monto_hoy,
             COALESCE(SUM(CASE WHEN fecha_vencimiento IS NOT NULL AND TRIM(fecha_vencimiento) != '' AND SUBSTR(fecha_vencimiento, 1, 10) > ? THEN 1 ELSE 0 END), 0) AS programadas
      FROM cuota
      WHERE id_conductor = ?
        AND estado IN ('pendiente','parcial')
    ''', [hoy, hoy, hoy, hoy, hoy, hoy, idConductor]);

    if (res.isEmpty) {
      return {
        'debe_total': 0.0,
        'cuotas_pendientes': 0,
        'vencidas': 0,
        'vencen_hoy': 0,
        'monto_hoy': 0.0,
        'programadas': 0,
      };
    }
    return {
      'debe_total': (res.first['debe_total'] as num?)?.toDouble() ?? 0.0,
      'cuotas_pendientes':
          (res.first['cuotas_pendientes'] as num?)?.toInt() ?? 0,
      'vencidas': (res.first['vencidas'] as num?)?.toInt() ?? 0,
      'vencen_hoy': (res.first['vencen_hoy'] as num?)?.toInt() ?? 0,
      'monto_hoy': (res.first['monto_hoy'] as num?)?.toDouble() ?? 0.0,
      'programadas': (res.first['programadas'] as num?)?.toInt() ?? 0,
    };
  }

  /// Lista de cuotas de un conductor agrupadas por concepto (tipo de cuota).
  /// Separa el total del plan (`total` y `pagado`), la deuda atrasada (`saldo`),
  /// lo que toca pagar hoy (`vencen_hoy` y `monto_hoy`) y la próxima fecha (`proxima_fecha`).
  Future<List<Map<String, dynamic>>> cuotasAgrupadasConductor(
    String idConductor,
  ) async {
    final db = await _dh.database;
    final hoy = DateTime.now().toIso8601String().substring(0, 10);
    // Solo cuenta como deuda atrasada si ya pasó la fecha de pago (< hoy) o es multa sin fecha futura
    const condDeuda =
        "q.estado IN ('pendiente','parcial') AND ((q.fecha_vencimiento IS NULL OR TRIM(q.fecha_vencimiento) = '') OR SUBSTR(q.fecha_vencimiento, 1, 10) < ?)";
    const condHoy =
        "q.estado IN ('pendiente','parcial') AND q.fecha_vencimiento IS NOT NULL AND TRIM(q.fecha_vencimiento) != '' AND SUBSTR(q.fecha_vencimiento, 1, 10) = ?";
    return await db.rawQuery('''
      SELECT t.id_tipo_cuota, t.nombre, t.categoria, t.descripcion,
             COALESCE(SUM(q.monto), 0) AS total,
             COALESCE(SUM(q.monto_pagado), 0) AS pagado,
             COALESCE(SUM(CASE WHEN $condDeuda THEN (q.monto - q.monto_pagado) ELSE 0 END), 0) AS saldo,
             COALESCE(SUM(q.monto - q.monto_pagado), 0) AS saldo_total_plan,
             COALESCE(SUM(CASE WHEN q.fecha_vencimiento IS NOT NULL AND TRIM(q.fecha_vencimiento) != '' AND SUBSTR(q.fecha_vencimiento, 1, 10) < ? AND q.estado IN ('pendiente','parcial') THEN 1 ELSE 0 END), 0) AS vencidas,
             COALESCE(SUM(CASE WHEN $condHoy THEN 1 ELSE 0 END), 0) AS vencen_hoy,
             COALESCE(SUM(CASE WHEN $condHoy THEN (q.monto - q.monto_pagado) ELSE 0 END), 0) AS monto_hoy,
             MIN(CASE WHEN q.estado IN ('pendiente','parcial') AND q.fecha_vencimiento IS NOT NULL AND TRIM(q.fecha_vencimiento) != '' AND SUBSTR(q.fecha_vencimiento, 1, 10) >= ? THEN SUBSTR(q.fecha_vencimiento, 1, 10) END) AS proxima_fecha,
             COUNT(*) AS total_cuotas,
             COALESCE(SUM(CASE WHEN q.estado = 'pagado' THEN 1 ELSE 0 END), 0) AS pagadas,
             MAX(q.fecha_vencimiento) AS ultima_fecha
      FROM cuota q
      JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
      WHERE q.id_conductor = ? AND q.estado != 'anulado'
      GROUP BY t.id_tipo_cuota
      ORDER BY saldo DESC, monto_hoy DESC, proxima_fecha ASC, t.nombre ASC
    ''', [hoy, hoy, hoy, hoy, hoy, idConductor]);
  }

  /// Cronograma de cuotas de un conductor dentro de un tipo de cuota específico.
  Future<List<Map<String, dynamic>>> cronogramaCuotasConductor(
    String idConductor,
    String idTipoCuota,
  ) async {
    final db = await _dh.database;
    return await db.rawQuery('''
      SELECT q.id_cuota, q.id_ronda, q.concepto, q.monto, q.monto_pagado,
             (q.monto - q.monto_pagado) AS saldo,
             q.fecha, q.fecha_vencimiento, q.estado
      FROM cuota q
      WHERE q.id_conductor = ? AND q.id_tipo_cuota = ? AND q.estado != 'anulado'
      ORDER BY COALESCE(q.fecha_vencimiento, q.fecha) ASC, q.created_at ASC
    ''', [idConductor, idTipoCuota]);
  }

  /// Devuelve las rondas de Pasanaku pendientes donde [idConductor] es el beneficiario
  /// que recogerá el pozo. Marca `es_turno_actual = true` cuando ya estamos dentro de su
  /// semana de cobro/entrega (6 días antes de `fecha_limite` en adelante) para mostrarle
  /// el recordatorio en la vista "Mis cuotas".
  Future<List<Map<String, dynamic>>> obtenerTurnosPasanacoConductor(
    String idConductor,
  ) async {
    final db = await _dh.database;
    final rows = await db.rawQuery('''
      SELECT
        rp.id_ronda,
        rp.id_pasanaco,
        rp.numero_ronda,
        rp.fecha_limite,
        rp.fecha_entrega_programada,
        rp.monto_total,
        rp.estado,
        p.nombre AS pasanaco_nombre,
        p.id_tipo_cuota,
        COALESCE((
          SELECT SUM(q.monto_pagado)
          FROM cuota q
          WHERE q.id_ronda = rp.id_ronda AND q.estado != 'anulado'
        ), 0) AS recaudado,
        COALESCE((
          SELECT SUM(CASE WHEN q.estado = 'pagado' THEN 1 ELSE 0 END)
          FROM cuota q
          WHERE q.id_ronda = rp.id_ronda AND q.estado != 'anulado'
        ), 0) AS aportes_pagados,
        COALESCE((
          SELECT COUNT(*)
          FROM cuota q
          WHERE q.id_ronda = rp.id_ronda AND q.estado != 'anulado'
        ), 0) AS total_aportes
      FROM ronda_pasanaco rp
      JOIN pasanaco p ON p.id_pasanaco = rp.id_pasanaco
      WHERE rp.id_conductor_beneficiario = ?
        AND LOWER(rp.estado) != 'entregada'
        AND LOWER(p.estado) != 'finalizado'
      ORDER BY COALESCE(rp.fecha_entrega_programada, rp.fecha_limite) ASC
    ''', [idConductor]);

    final ahora = DateTime.now();
    final hoy = DateTime(ahora.year, ahora.month, ahora.day);
    final hoyIso =
        '${hoy.year.toString().padLeft(4, '0')}-${hoy.month.toString().padLeft(2, '0')}-${hoy.day.toString().padLeft(2, '0')}';

    return rows.map((raw) {
      final m = Map<String, dynamic>.from(raw);
      final fechaLimiteStr = (m['fecha_limite'] ?? '').toString().trim();
      final fechaEntregaStr =
          (m['fecha_entrega_programada'] ?? '').toString().trim();

      bool esTurnoActual = false;
      bool esDiaEntrega = false;
      if (fechaLimiteStr.length >= 10) {
        final partes = fechaLimiteStr.substring(0, 10).split('-');
        if (partes.length == 3) {
          final y = int.tryParse(partes[0]);
          final mo = int.tryParse(partes[1]);
          final d = int.tryParse(partes[2]);
          if (y != null && mo != null && d != null) {
            final fechaLimite = DateTime(y, mo, d);
            // Misma regla exacta que en Pasanaku: el turno pasa a activo el mismo día de su fecha de pago
            esTurnoActual = !hoy.isBefore(fechaLimite);
          }
        }
      }
      if (fechaEntregaStr.length >= 10 &&
          fechaEntregaStr.substring(0, 10) == hoyIso) {
        esDiaEntrega = true;
        esTurnoActual = true;
      }

      m['es_turno_actual'] = esTurnoActual;
      m['es_dia_entrega'] = esDiaEntrega;
      return m;
    }).toList();
  }

  /// Historial de pagos realizados por un conductor para un tipo de cuota específico.
  Future<List<Map<String, dynamic>>> pagosConductorConcepto(
    String idConductor,
    String idTipoCuota,
  ) async {
    final db = await _dh.database;
    return await db.rawQuery('''
      SELECT p.id_pago, p.id_cuota, p.nro_recibo, p.fecha, p.metodo,
             p.monto AS monto_pagado, p.monto, p.observacion,
             p.created_at, q.concepto, t.nombre AS tipo_nombre,
             c.nombre AS conductor_nombre, c.ci AS conductor_ci,
             q.monto AS total_cuota,
             (q.monto - q.monto_pagado) AS saldo_restante
      FROM pago p
      JOIN cuota q ON q.id_cuota = p.id_cuota
      JOIN conductor c ON c.id_conductor = q.id_conductor
      JOIN tipo_cuota t ON t.id_tipo_cuota = q.id_tipo_cuota
      WHERE q.id_conductor = ? AND q.id_tipo_cuota = ?
      ORDER BY p.fecha DESC, p.created_at DESC
    ''', [idConductor, idTipoCuota]);
  }

  /// Resumen general de choferes para la vista del Supervisor (solo lectura).
  /// Solo suma como deuda (`debe`) las cuotas cuya fecha de pago ya pasó (< hoy)
  /// o multas inmediatas sin fecha futura.
  Future<List<Map<String, dynamic>>> resumenChoferesSupervisor() async {
    final db = await _dh.database;
    final hoy = DateTime.now().toIso8601String().substring(0, 10);
    const condDeuda =
        "((q.fecha_vencimiento IS NULL OR TRIM(q.fecha_vencimiento) = '') OR SUBSTR(q.fecha_vencimiento, 1, 10) < ?)";
    return await db.rawQuery('''
      SELECT c.id_conductor, c.nombre, c.numero_interno, c.telefono, c.ci, c.foto,
             COALESCE(SUM(CASE WHEN q.id_cuota IS NOT NULL AND $condDeuda THEN (q.monto - q.monto_pagado) ELSE 0 END), 0) AS debe,
             COALESCE(SUM(CASE WHEN q.fecha_vencimiento IS NOT NULL AND TRIM(q.fecha_vencimiento) != '' AND SUBSTR(q.fecha_vencimiento, 1, 10) < ? AND q.estado IN ('pendiente','parcial') THEN 1 ELSE 0 END), 0) AS vencidas,
             COALESCE(SUM(CASE WHEN q.id_cuota IS NOT NULL AND $condDeuda THEN 1 ELSE 0 END), 0) AS cuotas_debe,
             COUNT(q.id_cuota) AS total_cuotas_asignadas
      FROM conductor c
      LEFT JOIN cuota q ON q.id_conductor = c.id_conductor
                       AND q.estado IN ('pendiente','parcial')
      WHERE c.estado = 'activo'
      GROUP BY c.id_conductor
      ORDER BY debe DESC, c.numero_interno ASC, c.nombre ASC
    ''', [hoy, hoy, hoy]);
  }
}
