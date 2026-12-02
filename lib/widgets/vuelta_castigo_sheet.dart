// lib/widgets/vuelta_castigo_sheet.dart
//
// Hoja de monitoreo GPS en vivo exclusivo para CUMPLIR / SUPERVISAR VUELTAS DE CASTIGO:
//  - Modo Conductor: usa FiltroGpsKalman + Activity Recognition + stream compartido de GpsService
//    y se sincroniza en tiempo real con UbicacionVivoService (segundo plano) sin pausas manuales.
//  - Modo Seguimiento Remoto (Superadmin / Admin / Supervisor / Inspector): consulta la ubicación
//    GPS en vivo del celular del conductor y sus vueltas reales directamente desde Supabase,
//    sin usar el GPS local del supervisor ni del emulador.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../core/filtro_gps_kalman.dart';
import '../domain/reglas_asistencia.dart';
import '../domain/ruta_continental.dart';
import '../services/actividad_movimiento_service.dart';
import '../services/database_helper.dart';
import '../services/gps_service.dart';
import '../services/sesion_service.dart';
import '../services/supabase_sync_service.dart';
import '../services/traza_vuelta_service.dart';
import '../services/ubicacion_vivo_service.dart';
import 'avatar_conductor.dart';
import 'ubicacion_azul.dart';

const _kVerde = Color(0xFF02634C);
const _kVerdeClaro = Color(0xFFE6F4F0);
const _kAzul = Color(0xFF1D4ED8);
const _kAzulClaro = Color(0xFFEFF6FF);
const _kAmbar = Color(0xFFD97706);
const _kRojo = Color(0xFFDC2626);
const _kRojoClaro = Color(0xFFFEE2E2);
const _kTexto = Color(0xFF0F172A);
const _kMuted = Color(0xFF64748B);

enum _EstadoVuelta { cumplida, enCurso, pendiente }

class _VueltaInfo {
  final int numero;
  final _EstadoVuelta estado;
  final String fecha;
  final String? horaSalida;
  final String? horaPasoB;
  final String? horaLlegada;
  final double? distanciaM;
  final List<LatLng> trazaReal;
  final double progreso;

  const _VueltaInfo({
    required this.numero,
    required this.estado,
    required this.fecha,
    this.horaSalida,
    this.horaPasoB,
    this.horaLlegada,
    this.distanciaM,
    this.trazaReal = const [],
    this.progreso = 0,
  });

  bool get tieneTrazadoReal => trazaReal.length >= 2;
}

class VueltaCastigoSheet extends StatefulWidget {
  final Map<String, dynamic> datos;

  const VueltaCastigoSheet({super.key, required this.datos});

  static Future<void> mostrar(
    BuildContext context,
    Map<String, dynamic> datos,
  ) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => VueltaCastigoSheet(datos: datos),
    );
  }

  @override
  State<VueltaCastigoSheet> createState() => _VueltaCastigoSheetState();
}

class _VueltaCastigoSheetState extends State<VueltaCastigoSheet> {
  final MapController _mapController = MapController();
  final FiltroGpsKalman _kalman = FiltroGpsKalman();

  // Circuito suavizado de respaldo en azul (calculado una sola vez, seguro para Hot Reload)
  static final List<LatLng> _circuitoAzulSuave =
      FiltroGpsKalman.suavizarCurvaCatmullRom(
    RutaContinental.circuitoCompleto,
    pasosPorSegmento: 3,
  );
  static final List<({LatLng punto, double rumboGrados})> _flechasCircuitoAzul =
      FiltroGpsKalman.generarFlechasRuta(
    _circuitoAzulSuave,
    maxFlechas: 10,
  );

  bool _mapaListo = false;
  bool _satelite = true;
  bool _seguirGps = true;

  late int _hechas;
  late int _meta;
  late List<String> _horasCierre;
  List<Map<String, dynamic>> _vueltasRegistradas = [];
  Map<String, TrazaVuelta> _trazasPorVuelta = {};
  late List<_VueltaInfo> _vueltas;
  int _seleccion = 0;
  bool _seleccionManualUsuario = false;

  // Estado GPS (local del conductor O remoto del conductor desde Supabase)
  StreamSubscription<Position>? _subGps;
  StreamSubscription<CompassEvent>? _subBrujula;
  Timer? _timerRemoto;
  UbicacionRemota? _ubicacionRemota;
  bool _cargandoRemoto = false;

  LatLng? _posFiltrada;
  double? _precisionM;
  final List<LatLng> _rastroGps = [];
  double _velocidadKmh = 0.0;
  double _distanciaRecorridaM = 0.0;
  double _rumboGrados = 0.0;
  final ValueNotifier<double> _rumboNotifier = ValueNotifier<double>(0.0);
  bool _rumboValido = false;
  bool _brujulaDisponible = false;

  bool _enA = false;
  bool _enB = false;
  double? _distA;
  double? _distB;

  /// Etapa de la vuelta actual:
  /// null = aún no pisó Punto A
  /// 'A'  = salió de Punto A (rumbo a Punto B)
  /// 'B'  = ya pasó por Punto B (regresando a Punto A para completar vuelta)
  String? _ladoActual;
  String? _horaSalidaEnCurso;
  String? _horaPasoBEnCurso;
  int _lecturasEnA = 0;
  int _lecturasEnB = 0;
  DateTime? _ultimaVueltaTime;
  bool _guardandoVuelta = false;
  bool _consultandoRemoto = false;
  int _contadorPollRemoto = 0;

  String get _idConductor =>
      widget.datos['id_conductor']?.toString() ??
      SesionService.instance.idConductor ??
      '';

  String get _idSancion => widget.datos['id_sancion']?.toString() ?? '';

  String get _hoyIso {
    final now = DateTime.now();
    return '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
  }

  bool get _esFechaHoy => _fechaSancion == _hoyIso;

  String get _fechaSancion {
    final raw = widget.datos['fecha']?.toString().trim() ?? '';
    if (raw.length >= 10) return raw.substring(0, 10);
    return _hoyIso;
  }

  String get _nombreConductor =>
      (widget.datos['conductor'] ??
              widget.datos['conductor_nombre'] ??
              'Conductor')
          .toString();

  String get _primerNombre {
    final partes = _nombreConductor.trim().split(RegExp(r'\s+'));
    return partes.isNotEmpty && partes.first.isNotEmpty
        ? partes.first
        : 'El conductor';
  }

  /// Verdadero cuando un Supervisor / Superadmin / Inspector / Admin inspecciona
  /// la sanción de otro conductor: muestra el GPS real de ese conductor desde
  /// Supabase en vez del GPS local del supervisor/emulador.
  bool get _esSeguimientoRemoto {
    final miId = SesionService.instance.idConductor;
    return _idConductor.isNotEmpty &&
        (miId == null || miId.isEmpty || miId != _idConductor);
  }

  @override
  void initState() {
    super.initState();

    _hechas = (widget.datos['vueltas_hechas'] as num?)?.toInt() ??
        (widget.datos['vueltas_cumplidas'] as num?)?.toInt() ??
        0;
    _meta = (widget.datos['vueltas_meta'] as num?)?.toInt() ??
        (widget.datos['vueltas_asignadas'] as num?)?.toInt() ??
        2;
    if (_meta <= 0) _meta = 2;
    _horasCierre = ((widget.datos['horas_cierre'] as List?) ?? const [])
        .map((e) => e?.toString() ?? '')
        .where((s) => s.isNotEmpty)
        .toList();

    if (!_esSeguimientoRemoto &&
        UbicacionVivoService.instance.pasoPorParadaBLocal) {
      _ladoActual = 'B';
    }

    if (_hechas >= _meta) {
      // Al abrir una sanción ya cumplida, dejar seleccionado Vuelta 1 y mostrar todo el recorrido en el mapa
      _seleccion = 0;
      _seguirGps = false;
    }

    _recalcularListaVueltas();

    SupabaseSyncService.instance.cambiosRemotosNotifier.addListener(
      _onActualizacionExterna,
    );
    UbicacionVivoService.instance.vueltasActualizadasNotifier.addListener(
      _onActualizacionExterna,
    );

    if (_esSeguimientoRemoto) {
      _iniciarSeguimientoRemoto();
    } else {
      _iniciarBrujula();
      _iniciarGpsLocalConductor();
    }
    _sincronizarDesdeBd();
  }

  @override
  void dispose() {
    SupabaseSyncService.instance.cambiosRemotosNotifier.removeListener(
      _onActualizacionExterna,
    );
    UbicacionVivoService.instance.vueltasActualizadasNotifier.removeListener(
      _onActualizacionExterna,
    );
    _subGps?.cancel();
    _subBrujula?.cancel();
    _timerRemoto?.cancel();
    _rumboNotifier.dispose();
    super.dispose();
  }

  void _onActualizacionExterna() {
    if (!mounted) return;
    if (!_esSeguimientoRemoto &&
        UbicacionVivoService.instance.pasoPorParadaBLocal) {
      _ladoActual = 'B';
    }
    _sincronizarDesdeBd();
  }

  // ---------------------------------------------------------------------------
  // Sincronización de sanción y vueltas (SQLite + Supabase)
  // ---------------------------------------------------------------------------
  Future<void> _sincronizarDesdeBd() async {
    if (_idConductor.isEmpty) return;
    try {
      await DatabaseHelper.instance.sincronizarHorariosSanciones();
      final db = await DatabaseHelper.instance.database;

      List<Map<String, dynamic>> sanciones;
      if (_idSancion.isNotEmpty) {
        sanciones = await db.query(
          'sancion',
          where: 'id_sancion = ?',
          whereArgs: [_idSancion],
          limit: 1,
        );
      } else {
        sanciones = await db.query(
          'sancion',
          where: 'id_conductor = ?',
          whereArgs: [_idConductor],
          orderBy:
              "CASE WHEN estado = 'pendiente' THEN 0 ELSE 1 END, fecha DESC, created_at DESC",
          limit: 1,
        );
      }

      var metaNueva = _meta;
      var hechasNuevas = _hechas;
      if (sanciones.isNotEmpty) {
        final s = sanciones.first;
        final asig = (s['vueltas_asignadas'] as num?)?.toInt() ?? 2;
        final cump = (s['vueltas_cumplidas'] as num?)?.toInt() ?? 0;
        metaNueva = asig > 0 ? asig : 2;
        hechasNuevas = cump.clamp(0, metaNueva);
      }

      // Buscar únicamente vueltas de castigo de la fecha de la sanción
      // (a partir de las 21:00 / 9:00 PM o registradas como 'sancion').
      final filasLocales = await db.rawQuery('''
        SELECT id_vuelta, fecha, hora, tipo
        FROM vueltas
        WHERE id_conductor = ?
          AND SUBSTR(COALESCE(NULLIF(TRIM(fecha), ''), created_at), 1, 10) = ?
        ORDER BY created_at ASC, hora ASC
      ''', [_idConductor, _fechaSancion]);

      bool esVueltaCastigo(Map<String, dynamic> f) {
        final tipo = f['tipo']?.toString().toLowerCase() ?? '';
        final hora = f['hora']?.toString() ?? '';
        return tipo == 'sancion' ||
            (hora.isNotEmpty &&
                ReglasAsistencia.esHoraCastigo(
                  horaActual: hora,
                  horaInicioCastigo: '21:00',
                ));
      }

      var registros = filasLocales
          .where(esVueltaCastigo)
          .map((f) => Map<String, dynamic>.from(f))
          .toList();

      // En modo seguimiento remoto, consultar también Supabase directamente por si el
      // ciclo periódico de sincronización todavía no bajó las vueltas recientes.
      if (_esSeguimientoRemoto) {
        final remotas = await UbicacionVivoService.instance
            .obtenerVueltasFechaRemoto(_idConductor, fecha: _fechaSancion);
        if (remotas != null) {
          final castigoRemotas = remotas
              .where(esVueltaCastigo)
              .map((f) => Map<String, dynamic>.from(f))
              .toList();
          if (castigoRemotas.length >= registros.length) {
            registros = castigoRemotas;
          }
        }
      }

      final horas = registros
          .map((f) => f['hora']?.toString() ?? '')
          .where((h) => h.isNotEmpty)
          .toList();

      if (registros.length > hechasNuevas) {
        hechasNuevas = registros.length.clamp(0, metaNueva);
      }

      // Cargar las trazas GPS reales guardadas para cada vuelta (SQLite + Supabase)
      final idsVuelta = registros
          .map((f) => f['id_vuelta']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toList();
      final trazas = idsVuelta.isNotEmpty
          ? await TrazaVueltaService.instance.obtenerTrazasParaVueltas(idsVuelta)
          : const <String, TrazaVuelta>{};

      if (!mounted) return;
      setState(() {
        _meta = metaNueva;
        _hechas = hechasNuevas.clamp(0, _meta);
        _vueltasRegistradas = registros;
        _trazasPorVuelta = trazas;
        _horasCierre = horas;
        if (_hechas >= _meta) {
          _ladoActual = null;
        }
        _recalcularListaVueltas();
      });
    } catch (_) {}
  }

  void _recalcularListaVueltas() {
    _vueltas = _calcularVueltas();
    if (_seleccionManualUsuario && _vueltas.isNotEmpty) {
      _seleccion = _seleccion.clamp(0, _vueltas.length - 1);
      return;
    }
    final idxEnCurso = _vueltas.indexWhere(
      (v) => v.estado == _EstadoVuelta.enCurso,
    );
    if (idxEnCurso >= 0) {
      _seleccion = idxEnCurso;
    } else if (_hechas >= _meta) {
      _seleccion = 0;
    } else {
      _seleccion = _hechas.clamp(0, _vueltas.length - 1);
    }
  }

  void _seleccionarVuelta(int i) {
    setState(() {
      _seleccionManualUsuario = true;
      _seleccion = i.clamp(0, _vueltas.length - 1);
    });
    final sel = _vueltas[_seleccion];
    if (sel.estado == _EstadoVuelta.cumplida) {
      if (sel.tieneTrazadoReal) {
        _encuadrarPuntos(sel.trazaReal);
      } else {
        _encuadrarPuntos([
          ...RutaContinental.circuitoCompleto,
          ...RutaContinental.rectanguloParadaA,
          ...RutaContinental.rectanguloParadaB,
        ]);
      }
    } else if (sel.estado == _EstadoVuelta.enCurso && _posFiltrada != null) {
      setState(() => _seguirGps = true);
      if (_mapaListo) {
        _mapController.move(_posFiltrada!, 17.8);
      }
    }
  }

  void _encuadrarPuntos(List<LatLng> puntos) {
    if (!_mapaListo || puntos.length < 2) return;
    setState(() => _seguirGps = false);
    _mapController.fitCamera(
      CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(puntos),
        padding: const EdgeInsets.all(34),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // MODO 1: Seguimiento remoto en vivo (Supervisor / Superadmin / Inspector / Admin)
  // ---------------------------------------------------------------------------
  void _iniciarSeguimientoRemoto() {
    setState(() => _cargandoRemoto = true);
    _consultarUbicacionRemota(forzarVueltas: true);
    _timerRemoto?.cancel();
    _timerRemoto = Timer.periodic(const Duration(milliseconds: 1500), (_) {
      _contadorPollRemoto++;
      _consultarUbicacionRemota(forzarVueltas: _contadorPollRemoto % 3 == 0);
    });
  }

  Future<void> _consultarUbicacionRemota({bool forzarVueltas = false}) async {
    if (_consultandoRemoto || !mounted || _idConductor.isEmpty) return;
    _consultandoRemoto = true;
    try {
      final rem = await UbicacionVivoService.instance
          .obtenerUbicacionConductor(_idConductor);

      if (forzarVueltas) {
        await _sincronizarDesdeBd();
      }

      if (!mounted) return;
      if (rem == null) {
        setState(() => _cargandoRemoto = false);
        return;
      }

      final punto = LatLng(rem.lat, rem.lon);
      final previa = _posFiltrada;
      final despM = previa == null
          ? 0.0
          : ReglasAsistencia.calcularDistanciaMetros(
              lat1: previa.latitude,
              lon1: previa.longitude,
              lat2: punto.latitude,
              lon2: punto.longitude,
            );

      final dA = RutaContinental.distanciaAlRectanguloMetros(
        punto,
        RutaContinental.rectanguloParadaA,
      );
      final dB = RutaContinental.distanciaAlRectanguloMetros(
        punto,
        RutaContinental.rectanguloParadaB,
      );
      final ahoraEnA = RutaContinental.estaEnZonaParadaA(punto);
      final ahoraEnB = RutaContinental.estaEnZonaParadaB(punto);

      setState(() {
        _cargandoRemoto = false;
        _ubicacionRemota = rem;
        _posFiltrada = punto;
        _precisionM = rem.precisionM;
        _velocidadKmh = rem.velocidadKmh;
        _distA = ahoraEnA ? 0.0 : dA;
        _distB = ahoraEnB ? 0.0 : dB;
        _enA = ahoraEnA;
        _enB = ahoraEnB;

        if (rem.rumbo > 0 || despM >= 3.0) {
          _rumboGrados = despM >= 3.0 && previa != null
              ? FiltroGpsKalman.calcularRumboGrados(previa, punto)
              : rem.rumbo;
          _rumboNotifier.value = _rumboGrados;
          _rumboValido = true;
        }

        if (previa != null && despM >= 3.0 && despM <= 250.0) {
          _distanciaRecorridaM += despM;
        }

        if (_rastroGps.isEmpty) {
          _rastroGps.add(punto);
        } else {
          final distRastro = ReglasAsistencia.calcularDistanciaMetros(
            lat1: _rastroGps.last.latitude,
            lon1: _rastroGps.last.longitude,
            lat2: punto.latitude,
            lon2: punto.longitude,
          );
          if (distRastro >= 5.0) {
            if (distRastro > 500.0) {
              _rastroGps
                ..clear()
                ..add(punto);
            } else {
              _rastroGps.add(punto);
              if (_rastroGps.length > 400) _rastroGps.removeAt(0);
            }
          }
        }

        // Reflejar estado de vuelta en curso solo si la sanción es de HOY y ya son >= 21:00 (9:00 PM)
        if (_esFechaHoy) {
          final ahoraLocal = DateTime.now();
          final hhmmAhora =
              '${ahoraLocal.hour.toString().padLeft(2, '0')}:${ahoraLocal.minute.toString().padLeft(2, '0')}';
          final enHorarioCastigo = ReglasAsistencia.esHoraCastigo(
            horaActual: hhmmAhora,
            horaInicioCastigo: '21:00',
          );

          if (enHorarioCastigo) {
            if (rem.horaSalidaActual != null &&
                rem.horaSalidaActual!.isNotEmpty) {
              _horaSalidaEnCurso = rem.horaSalidaActual;
            }
            if (rem.horaPasoBActual != null &&
                rem.horaPasoBActual!.isNotEmpty) {
              _horaPasoBEnCurso = rem.horaPasoBActual;
            } else if (!rem.pasoPorParadaB) {
              _horaPasoBEnCurso = null;
            }

            if (_hechas < _meta) {
              if (rem.pasoPorParadaB || ahoraEnB) {
                _ladoActual = 'B';
              } else if (ahoraEnA || (_ladoActual == null && dA <= 60.0)) {
                _ladoActual = 'A';
              }
            } else {
              _ladoActual = null;
            }
          } else {
            _ladoActual = null;
          }
        }

        _recalcularListaVueltas();
      });

      if (_seguirGps && _mapaListo) {
        _mapController.move(punto, math.max(_mapController.camera.zoom, 17.6));
      }
    } catch (_) {
      if (mounted && _cargandoRemoto) {
        setState(() => _cargandoRemoto = false);
      }
    } finally {
      _consultandoRemoto = false;
    }
  }

  String _etiquetaAntiguedadRemota() {
    final rem = _ubicacionRemota;
    if (rem == null) return 'sin señal';
    return rem.haceCuantoTexto;
  }

  // ---------------------------------------------------------------------------
  // MODO 2: GPS local con FiltroGpsKalman (Conductor viendo su propia sanción)
  // ---------------------------------------------------------------------------
  void _iniciarBrujula() {
    try {
      final stream = FlutterCompass.events;
      if (stream == null) return;
      _subBrujula = stream.listen(
        (event) {
          final heading = event.heading;
          if (heading == null || heading.isNaN || !mounted) return;
          _brujulaDisponible = true;
          final delta = ((heading - _rumboGrados + 540) % 360) - 180;
          _rumboGrados = (_rumboGrados + delta * 0.30 + 360) % 360;
          _rumboNotifier.value = _rumboGrados;
          if (!_rumboValido) setState(() => _rumboValido = true);
        },
        onError: (_) => _brujulaDisponible = false,
      );
    } catch (_) {}
  }

  Future<void> _iniciarGpsLocalConductor() async {
    final err = await GpsService.instance.asegurarPermisos();
    if (err != null || !mounted) return;

    GpsService.instance
        .obtenerPosicionActual(timeout: const Duration(seconds: 6))
        .then((pos) {
      if (pos != null && mounted) {
        _procesarPosicionLocal(pos, permitirContarVuelta: true);
      }
    }).catchError((_) {});

    _subGps?.cancel();
    _subGps = GpsService.instance
        .obtenerStreamPosicion(distanceFilterM: 0, usarForeground: false)
        .listen(
      (pos) => _procesarPosicionLocal(pos, permitirContarVuelta: true),
      onError: (_) {},
    );
  }

  void _procesarPosicionLocal(
    Position p, {
    required bool permitirContarVuelta,
  }) {
    if (!mounted) return;

    final cruda = LatLng(p.latitude, p.longitude);
    final previa = _posFiltrada;
    final senalLimpia = p.accuracy > 0 && p.accuracy <= 18.0;
    final enParada = senalLimpia &&
        (RutaContinental.estaEnZonaParadaA(cruda) ||
            RutaContinental.estaEnZonaParadaB(cruda));
    final actividad = ActividadMovimientoService.instance;
    final rumboEntrada = (p.heading.isFinite && p.heading >= 0)
        ? p.heading
        : (_rumboValido ? _rumboGrados : null);

    LatLng filtrada = _kalman.procesar(
      cruda,
      accuracyM: p.accuracy,
      velocidadMs: p.speed.isFinite && p.speed > 0 ? p.speed : 0.0,
      tiempo: DateTime.now(),
      rumboGrados: rumboEntrada,
      sensorQuieto: actividad.estaQuietoConfirmado,
      sensorEnMovimiento: actividad.estaEnMovimientoConfirmado,
      forzarEnParada: enParada,
    );

    if (_kalman.ultimoFueRechazado) return;
    final fueReubicacion = _kalman.ultimoFueReubicacion;

    // Map Matching suave solo circulando en vehículo (>= 10 km/h)
    final circulandoEnVehiculo = p.speed.isFinite && p.speed >= 2.8;
    final mapMatch = FiltroGpsKalman.evaluarYProyectarEnRuta(
      filtrada,
      RutaContinental.circuitoCompleto,
      toleranciaPegadoM: 15.0,
      umbralDesvioM: 20.0,
      fuerza: 0.85,
    );
    if (circulandoEnVehiculo &&
        !enParada &&
        !fueReubicacion &&
        mapMatch.pegadoARuta) {
      filtrada = mapMatch.posicionAjustada;
    }

    final despM = (previa == null || fueReubicacion)
        ? 0.0
        : ReglasAsistencia.calcularDistanciaMetros(
            lat1: previa.latitude,
            lon1: previa.longitude,
            lat2: filtrada.latitude,
            lon2: filtrada.longitude,
          );

    final dA = RutaContinental.distanciaAlRectanguloMetros(
      filtrada,
      RutaContinental.rectanguloParadaA,
    );
    final dB = RutaContinental.distanciaAlRectanguloMetros(
      filtrada,
      RutaContinental.rectanguloParadaB,
    );
    final ahoraEnA = RutaContinental.estaEnZonaParadaA(filtrada);
    final ahoraEnB = RutaContinental.estaEnZonaParadaB(filtrada);

    bool completoVueltaAhora = false;
    final servicioSegundoPlanoActivo =
        UbicacionVivoService.instance.estaTransmitiendo;

    setState(() {
      _posFiltrada = filtrada;
      _precisionM = p.accuracy;
      _distA = ahoraEnA ? 0.0 : dA;
      _distB = ahoraEnB ? 0.0 : dB;
      _enA = ahoraEnA;
      _enB = ahoraEnB;

      _velocidadKmh = (p.speed >= 0.7 && despM >= 1.2) ? (p.speed * 3.6) : 0.0;

      final umbralMov = p.accuracy <= 10.0
          ? 3.0
          : (p.accuracy * 0.55).clamp(4.5, 12.0);
      if (!fueReubicacion &&
          previa != null &&
          p.accuracy <= 25.0 &&
          (p.speed >= 0.6 || p.accuracy <= 14.0) &&
          despM >= umbralMov &&
          despM <= 35.0) {
        _distanciaRecorridaM += despM;
      }

      if (!_brujulaDisponible && p.speed > 1.0 && p.heading >= 0) {
        final delta = ((p.heading - _rumboGrados + 540) % 360) - 180;
        _rumboGrados = (_rumboGrados + delta * 0.35 + 360) % 360;
        _rumboNotifier.value = _rumboGrados;
        _rumboValido = true;
      }

      if (p.accuracy <= 35.0) {
        if (fueReubicacion || _rastroGps.isEmpty) {
          _rastroGps
            ..clear()
            ..add(filtrada);
        } else {
          final distRastro = ReglasAsistencia.calcularDistanciaMetros(
            lat1: _rastroGps.last.latitude,
            lon1: _rastroGps.last.longitude,
            lat2: filtrada.latitude,
            lon2: filtrada.longitude,
          );
          final umbralRastro =
              math.max(4.5, (p.accuracy * 0.50).clamp(4.5, 10.0));
          if (distRastro >= umbralRastro) {
            _rastroGps.add(filtrada);
            if (_rastroGps.length > 400) _rastroGps.removeAt(0);
          }
        }
      }

      if (_hechas < _meta) {
        final ahora = DateTime.now();
        final hhmm =
            '${ahora.hour.toString().padLeft(2, '0')}:${ahora.minute.toString().padLeft(2, '0')}';
        final enHorarioCastigo = ReglasAsistencia.esHoraCastigo(
          horaActual: hhmm,
          horaInicioCastigo: '21:00',
        );

        if (!enHorarioCastigo) {
          _ladoActual = null;
        } else if (servicioSegundoPlanoActivo) {
          // Si UbicacionVivoService ya corre en segundo plano, sincronizamos su paso por B
          // y sus horarios reales para no contar dos veces la misma vuelta.
          _horaSalidaEnCurso = UbicacionVivoService.instance.horaSalidaActualLocal;
          _horaPasoBEnCurso = UbicacionVivoService.instance.horaPasoBActualLocal;
          if (UbicacionVivoService.instance.pasoPorParadaBLocal || ahoraEnB) {
            _ladoActual = 'B';
          } else if (ahoraEnA || (_ladoActual == null && dA <= 45.0)) {
            _ladoActual = 'A';
          }
        } else if (permitirContarVuelta &&
            p.accuracy > 0 &&
            p.accuracy <= 28.0) {
          if (ahoraEnB) {
            _lecturasEnB++;
            _lecturasEnA = 0;
            if (_lecturasEnB >= 2 && _ladoActual != 'B') {
              _ladoActual = 'B';
              _horaPasoBEnCurso = hhmm;
              HapticFeedback.mediumImpact();
            }
          } else if (ahoraEnA) {
            _lecturasEnA++;
            _lecturasEnB = 0;
            if (_lecturasEnA >= 2) {
              if (_ladoActual == 'B') {
                if (_ultimaVueltaTime == null ||
                    ahora.difference(_ultimaVueltaTime!).inSeconds >= 120) {
                  _ultimaVueltaTime = ahora;
                  _ladoActual = 'A';
                  completoVueltaAhora = true;
                }
              } else if (_ladoActual != 'A') {
                _ladoActual = 'A';
                _horaSalidaEnCurso = hhmm;
                _horaPasoBEnCurso = null;
                HapticFeedback.selectionClick();
              }
            }
          } else {
            _lecturasEnA = 0;
            _lecturasEnB = 0;
            if (_ladoActual == null && dA <= 35.0) {
              _ladoActual = 'A';
              _horaSalidaEnCurso ??= hhmm;
            }
          }
        }
      } else {
        _ladoActual = null;
      }

      _recalcularListaVueltas();
    });

    if (_seguirGps && _mapaListo) {
      _mapController.move(filtrada, math.max(_mapController.camera.zoom, 17.8));
    }

    if (completoVueltaAhora) {
      _guardarVueltaEnSqlite();
    }
  }

  Future<void> _guardarVueltaEnSqlite() async {
    if (_guardandoVuelta || _hechas >= _meta) return;
    _guardandoVuelta = true;
    try {
      HapticFeedback.heavyImpact();
      SystemSound.play(SystemSoundType.click);

      final ahora = DateTime.now();
      final horaStr =
          '${ahora.hour.toString().padLeft(2, '0')}:${ahora.minute.toString().padLeft(2, '0')}';

      if (_idConductor.isNotEmpty) {
        final vueltaCreada = await DatabaseHelper.instance.registrarVuelta(
          idConductor: _idConductor,
          tipo: 'sancion',
        );
        final idVuelta = vueltaCreada['id_vuelta']?.toString() ?? '';
        if (idVuelta.isNotEmpty) {
          await TrazaVueltaService.instance.guardarTraza(
            TrazaVuelta(
              idVuelta: idVuelta,
              idConductor: _idConductor,
              fecha: vueltaCreada['fecha']?.toString() ?? _hoyIso,
              horaSalida: _horaSalidaEnCurso,
              horaPasoB: _horaPasoBEnCurso,
              horaLlegada: vueltaCreada['hora']?.toString() ?? horaStr,
              distanciaM: _distanciaRecorridaM,
              puntos: List<LatLng>.from(_rastroGps),
            ),
          );
        }
      }

      if (!mounted) return;
      setState(() {
        _hechas = (_hechas + 1).clamp(0, _meta);
        _horasCierre.add(horaStr);
        _horaSalidaEnCurso = horaStr;
        _horaPasoBEnCurso = null;
        _rastroGps.clear();
        if (_posFiltrada != null) _rastroGps.add(_posFiltrada!);
        _distanciaRecorridaM = 0.0;
        // Progresión continua: si falta otra vuelta, queda listo en A automáticamente
        _ladoActual = _hechas < _meta ? 'A' : null;
        _recalcularListaVueltas();
      });

      await _sincronizarDesdeBd();
    } catch (_) {
    } finally {
      _guardandoVuelta = false;
    }
  }

  // ---------------------------------------------------------------------------
  // Cálculo de vueltas con trazas GPS reales y horarios exactos (sin inventar horas)
  // ---------------------------------------------------------------------------
  static String _fmtMetros(double m) =>
      m >= 1000 ? '${(m / 1000).toStringAsFixed(2)} km' : '${m.round()} m';

  static String _fechaBonita(String iso) {
    final limpio = iso.trim();
    if (limpio.length < 10) return limpio;
    final p = limpio.substring(0, 10).split('-');
    if (p.length != 3) return limpio;
    return '${p[2]}/${p[1]}/${p[0]}';
  }

  List<_VueltaInfo> _calcularVueltas() {
    final lista = <_VueltaInfo>[];
    final enRecorridoActivo =
        _hechas < _meta && (_ladoActual != null || _enA || _enB);

    final trazaEnCurso = !_esSeguimientoRemoto &&
            UbicacionVivoService.instance.trazaActualLocal.length >= 2
        ? UbicacionVivoService.instance.trazaActualLocal
        : _rastroGps;
    final distEnCurso = !_esSeguimientoRemoto &&
            UbicacionVivoService.instance.distanciaVueltaActualLocalM > 0
        ? UbicacionVivoService.instance.distanciaVueltaActualLocalM
        : (_ubicacionRemota?.distanciaVueltaActualM ?? _distanciaRecorridaM);

    for (int i = 1; i <= _meta; i++) {
      if (i <= _hechas) {
        final reg = _vueltasRegistradas.length >= i
            ? _vueltasRegistradas[i - 1]
            : null;
        final idVuelta = reg?['id_vuelta']?.toString() ?? '';
        final traza = idVuelta.isNotEmpty ? _trazasPorVuelta[idVuelta] : null;
        final fechaVuelta = traza?.fecha.isNotEmpty == true
            ? traza!.fecha
            : (reg?['fecha']?.toString().isNotEmpty == true
                ? reg!['fecha'].toString()
                : _fechaSancion);
        final horaLlegada = traza?.horaLlegada.isNotEmpty == true
            ? traza!.horaLlegada
            : (reg?['hora']?.toString().isNotEmpty == true
                ? reg!['hora'].toString()
                : (_horasCierre.length >= i ? _horasCierre[i - 1] : null));

        lista.add(
          _VueltaInfo(
            numero: i,
            estado: _EstadoVuelta.cumplida,
            fecha: fechaVuelta,
            horaSalida: traza?.horaSalida,
            horaPasoB: traza?.horaPasoB,
            horaLlegada: horaLlegada,
            distanciaM: (traza != null && traza.distanciaM > 0)
                ? traza.distanciaM
                : null,
            trazaReal: traza?.puntos ?? const [],
            progreso: 1.0,
          ),
        );
      } else if (i == _hechas + 1 && enRecorridoActivo) {
        final prog = _ladoActual == 'B' ? 0.65 : 0.25;
        lista.add(
          _VueltaInfo(
            numero: i,
            estado: _EstadoVuelta.enCurso,
            fecha: _fechaSancion,
            horaSalida: _horaSalidaEnCurso,
            horaPasoB: _ladoActual == 'B' ? _horaPasoBEnCurso : null,
            distanciaM: distEnCurso > 0 ? distEnCurso : null,
            trazaReal: trazaEnCurso,
            progreso: prog,
          ),
        );
      } else {
        lista.add(
          _VueltaInfo(
            numero: i,
            estado: _EstadoVuelta.pendiente,
            fecha: _fechaSancion,
          ),
        );
      }
    }
    return lista;
  }

  // ---------------------------------------------------------------------------
  // Colores / textos por estado
  // ---------------------------------------------------------------------------
  Color _color(_EstadoVuelta e) => switch (e) {
    _EstadoVuelta.cumplida => _kVerde,
    _EstadoVuelta.enCurso => _kAzul,
    _EstadoVuelta.pendiente => _kRojo,
  };

  Color _fondo(_EstadoVuelta e) => switch (e) {
    _EstadoVuelta.cumplida => _kVerdeClaro,
    _EstadoVuelta.enCurso => _kAzulClaro,
    _EstadoVuelta.pendiente => _kRojoClaro,
  };

  String _texto(_EstadoVuelta e) => switch (e) {
    _EstadoVuelta.cumplida => 'Cumplida',
    _EstadoVuelta.enCurso => 'En curso',
    _EstadoVuelta.pendiente => 'Pendiente',
  };

  IconData _icono(_EstadoVuelta e) => switch (e) {
    _EstadoVuelta.cumplida => Icons.check_circle_rounded,
    _EstadoVuelta.enCurso => Icons.directions_car_filled_rounded,
    _EstadoVuelta.pendiente => Icons.schedule_rounded,
  };

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    final v = widget.datos;
    final nombre = _nombreConductor;
    final unidad = (v['unidad'] ?? v['numero_interno'] ?? '-').toString();
    final placa = (v['placa'] ?? 'S/P').toString();

    final total = _hechas >= _meta
        ? _EstadoVuelta.cumplida
        : ((_hechas > 0 || _ladoActual != null)
            ? _EstadoVuelta.enCurso
            : _EstadoVuelta.pendiente);
    final sel = _vueltas[_seleccion.clamp(0, _vueltas.length - 1)];
    final bottom = MediaQuery.of(context).padding.bottom;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.93,
      ),
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 8),
            child: Container(
              width: 44,
              height: 4,
              decoration: BoxDecoration(
                color: const Color(0xFFCBD5E1),
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: Row(
              children: [
                AvatarConductor(
                  foto: (v['foto'] ?? v['conductor_foto']) as String?,
                  nombre: nombre,
                  radio: 24,
                  fontSize: 14,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        nombre,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: _kTexto,
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          if (_esSeguimientoRemoto) ...[
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: _ubicacionRemota?.esReciente == true
                                    ? const Color(0xFF10B981)
                                    : const Color(0xFF94A3B8),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 5),
                          ],
                          Expanded(
                            child: Text(
                              _esSeguimientoRemoto
                                  ? 'Móvil #$unidad • Placa: $placa • GPS en vivo'
                                  : 'Control de Vueltas de Castigo por GPS',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: _kMuted,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: _fondo(total),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        '$_hechas/$_meta vueltas',
                        style: TextStyle(
                          color: _color(total),
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                        ),
                      ),
                      Text(
                        _texto(total),
                        style: TextStyle(
                          color: _color(total),
                          fontWeight: FontWeight.w600,
                          fontSize: 10,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Color(0xFFF1F5F9)),
          Flexible(
            child: SingleChildScrollView(
              physics: const ClampingScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                20,
                12,
                20,
                bottom > 0 ? bottom + 16 : 20,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 1. Alerta GPS en vivo (del conductor remoto o del propio dispositivo)
                  _tarjetaAlertaGpsVueltas(),
                  const SizedBox(height: 14),

                  // 2. Selector de Vuelta 1 y Vuelta 2 en vivo
                  const Text(
                    'Progreso de vueltas por GPS',
                    style: TextStyle(
                      color: _kTexto,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _selectorVueltas(),
                  const SizedBox(height: 10),

                  // 3. Mapa Híbrido Satelital / Calles con trazado azul
                  _mapa(sel),
                  const SizedBox(height: 8),
                  _leyenda(),
                  const SizedBox(height: 12),

                  // 4. Horario limpio de la vuelta seleccionada (Fecha, Inicio y Finalización)
                  _resumenHorarioVuelta(sel),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Tarjeta de Alerta GPS en Vivo
  // ---------------------------------------------------------------------------
  Widget _tarjetaAlertaGpsVueltas() {
    final cumplidasTodas = _hechas >= _meta;
    final vueltaActualNum = (_hechas + 1).clamp(1, _meta);
    final remoto = _esSeguimientoRemoto;
    final hace = _etiquetaAntiguedadRemota();
    final ahora = DateTime.now();
    final hhmmAhora =
        '${ahora.hour.toString().padLeft(2, '0')}:${ahora.minute.toString().padLeft(2, '0')}';
    final enHorarioCastigo = ReglasAsistencia.esHoraCastigo(
      horaActual: hhmmAhora,
      horaInicioCastigo: '21:00',
    );

    Color bgCard;
    Color borderCard;
    Color iconBg;
    Color titleColor;
    IconData iconData;
    String titulo;
    String subtitulo1;
    String subtitulo2;

    if (cumplidasTodas) {
      bgCard = const Color(0xFFECFDF5);
      borderCard = const Color(0xFF10B981);
      iconBg = const Color(0xFF10B981);
      titleColor = const Color(0xFF065F46);
      iconData = Icons.verified_rounded;
      titulo = '¡Vueltas cumplidas ($_hechas/$_meta)!';
      subtitulo1 = remoto
          ? '$_primerNombre completó las $_meta vueltas de castigo por GPS'
          : 'Completaste las $_meta vueltas de castigo por GPS';
      subtitulo2 = remoto && _ubicacionRemota != null
          ? 'Sanción cerrada • GPS en vivo ($hace)'
          : 'Sanción cumplida y cerrada automáticamente';
    } else if (_esFechaHoy && !enHorarioCastigo) {
      bgCard = const Color(0xFFFFFBEB);
      borderCard = const Color(0xFFFCD34D);
      iconBg = const Color(0xFFD97706);
      titleColor = const Color(0xFF92400E);
      iconData = Icons.nightlight_round;
      titulo = 'Horario de castigo desde las 21:00';
      subtitulo1 = 'Las vueltas de castigo cuentan desde las 9:00 PM';
      subtitulo2 = 'Progreso actual: $_hechas/$_meta vueltas nocturnas';
    } else if (remoto && _ubicacionRemota == null) {
      bgCard = const Color(0xFFF8FAFC);
      borderCard = const Color(0xFFCBD5E1);
      iconBg = const Color(0xFF64748B);
      titleColor = const Color(0xFF334155);
      iconData = _cargandoRemoto
          ? Icons.gps_fixed_rounded
          : Icons.signal_wifi_off_rounded;
      titulo = _cargandoRemoto
          ? 'Buscando GPS de $_primerNombre…'
          : 'Sin señal GPS de $_primerNombre';
      subtitulo1 = _cargandoRemoto
          ? 'Consultando ubicación en vivo desde Supabase…'
          : 'El celular de $_primerNombre aún no transmite GPS';
      subtitulo2 = 'Progreso registrado hoy: $_hechas/$_meta vueltas';
    } else if (_enA) {
      bgCard = const Color(0xFFECFDF5);
      borderCard = const Color(0xFF10B981);
      iconBg = const Color(0xFF10B981);
      titleColor = const Color(0xFF065F46);
      iconData = Icons.check_circle_rounded;
      titulo = remoto
          ? '$_primerNombre está en el Punto A'
          : '¡Estás en el Punto A (Cruce Villadela)!';
      subtitulo1 = remoto
          ? 'En vivo ($hace) • Vuelta $vueltaActualNum ($_hechas/$_meta)'
          : 'Vuelta $vueltaActualNum iniciada • Progreso: $_hechas/$_meta vueltas';
      subtitulo2 = remoto
          ? 'Debe ir al Punto B (Teleférico) y regresar al Punto A'
          : 'Avanza al Punto B (Teleférico) y regresa al Punto A';
    } else if (_enB) {
      bgCard = const Color(0xFFFFFBEB);
      borderCard = const Color(0xFFF59E0B);
      iconBg = const Color(0xFFD97706);
      titleColor = const Color(0xFF92400E);
      iconData = Icons.u_turn_left_rounded;
      titulo = remoto
          ? '$_primerNombre está en el Punto B'
          : '¡Estás en el Punto B (Teleférico)!';
      subtitulo1 = remoto
          ? 'Retorno de Vuelta $vueltaActualNum • En vivo ($hace)'
          : 'Retorno de la Vuelta $vueltaActualNum registrado';
      subtitulo2 = remoto
          ? 'Al regresar al Punto A se sumará la Vuelta $vueltaActualNum'
          : 'Regresa al Punto A para completar la Vuelta $vueltaActualNum';
    } else if (_ladoActual == 'B') {
      bgCard = const Color(0xFFEFF6FF);
      borderCard = const Color(0xFF60A5FA);
      iconBg = const Color(0xFF2563EB);
      titleColor = const Color(0xFF1E40AF);
      iconData = Icons.directions_car_filled_rounded;
      titulo = 'Vuelta $vueltaActualNum en curso • Regresando al Punto A';
      subtitulo1 = _distA != null
          ? (remoto
              ? '$_primerNombre está a ${_fmtMetros(_distA!)} del Punto A'
              : 'Faltan ${_fmtMetros(_distA!)} para llegar al Punto A')
          : 'En camino hacia el Punto A (Cruce Villadela)';
      subtitulo2 = remoto
          ? 'En vivo ($hace) • Al pisar A suma Vuelta $vueltaActualNum'
          : 'Pisa el Punto A para sumar la Vuelta $vueltaActualNum ($_hechas/$_meta)';
    } else if (_ladoActual == 'A') {
      bgCard = const Color(0xFFEFF6FF);
      borderCard = const Color(0xFF60A5FA);
      iconBg = const Color(0xFF2563EB);
      titleColor = const Color(0xFF1E40AF);
      iconData = Icons.directions_car_filled_rounded;
      titulo = 'Vuelta $vueltaActualNum en curso • Rumbo al Punto B';
      subtitulo1 = _distB != null
          ? (remoto
              ? '$_primerNombre está a ${_fmtMetros(_distB!)} del Punto B'
              : 'Estás a ${_fmtMetros(_distB!)} del Punto B (Teleférico)')
          : 'Dirigiéndose hacia el Punto B (Teleférico)';
      subtitulo2 = remoto
          ? 'En vivo ($hace) • Debe llegar al Punto B y volver a A'
          : 'Pisa el Punto B y vuelve al Punto A ($_hechas/$_meta vueltas)';
    } else {
      bgCard = const Color(0xFFFEF2F2);
      borderCard = const Color(0xFFFCA5A5);
      iconBg = const Color(0xFFEF4444);
      titleColor = const Color(0xFF991B1B);
      iconData = Icons.warning_amber_rounded;
      titulo = remoto
          ? '$_primerNombre fuera del punto de control'
          : 'No estás en el punto de control';
      subtitulo1 = _distA != null
          ? (remoto
              ? 'A ${_fmtMetros(_distA!)} del Punto A • En vivo ($hace)'
              : 'Estás a ${_fmtMetros(_distA!)} del Punto A (Cruce Villadela)')
          : 'Esperando señal GPS del dispositivo…';
      subtitulo2 = remoto
          ? 'Progreso actual: $_hechas/$_meta vueltas de castigo'
          : 'Pisa el Punto A para iniciar la Vuelta $vueltaActualNum ($_hechas/$_meta)';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: bgCard,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: borderCard, width: 1.6),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: iconBg,
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(iconData, color: Colors.white, size: 24),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  titulo,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: titleColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitulo1,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _kTexto,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  subtitulo2,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: titleColor,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () {
              setState(() => _seguirGps = true);
              if (_posFiltrada != null && _mapaListo) {
                _mapController.move(_posFiltrada!, 17.8);
              }
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: _seguirGps ? _kVerde : Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFB7DFD5)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _seguirGps
                        ? Icons.my_location_rounded
                        : Icons.location_searching_rounded,
                    color: _seguirGps ? Colors.white : _kVerde,
                    size: 14,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    remoto ? (_seguirGps ? 'Siguiendo' : 'Ubicar') : 'Mi GPS',
                    style: TextStyle(
                      color: _seguirGps ? Colors.white : _kVerde,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Selector de vuelta (Vuelta 1 | Vuelta 2)
  // ---------------------------------------------------------------------------
  Widget _selectorVueltas() {
    return Row(
      children: [
        for (int i = 0; i < _vueltas.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(child: _chipVuelta(i)),
        ],
      ],
    );
  }

  Widget _chipVuelta(int i) {
    final info = _vueltas[i];
    final activo = _seleccion == i;
    final color = _color(info.estado);
    return GestureDetector(
      onTap: () => _seleccionarVuelta(i),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: activo ? color : _fondo(info.estado),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: color,
            width: activo ? 1.8 : 1.2,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              _icono(info.estado),
              size: 16,
              color: activo ? Colors.white : color,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                'Vuelta ${info.numero} • ${_texto(info.estado)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: activo ? Colors.white : color,
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Mapa Híbrido Satelital / Calles estilo Google Maps con ruta suavizada + GPS
  // ---------------------------------------------------------------------------
  Widget _mapa(_VueltaInfo vuelta) {
    final circuito = RutaContinental.circuitoCompleto;
    final color = _color(vuelta.estado);
    final mostrandoTrazaGrabada =
        vuelta.estado == _EstadoVuelta.cumplida && vuelta.tieneTrazadoReal;
    final List<LatLng> puntosAzul = mostrandoTrazaGrabada
        ? vuelta.trazaReal
        : (vuelta.estado == _EstadoVuelta.cumplida
            ? _circuitoAzulSuave
            : (vuelta.estado == _EstadoVuelta.enCurso && vuelta.tieneTrazadoReal
                ? vuelta.trazaReal
                : _rastroGps));
    final flechasAzules = mostrandoTrazaGrabada
        ? FiltroGpsKalman.generarFlechasRuta(vuelta.trazaReal, maxFlechas: 10)
        : (vuelta.estado == _EstadoVuelta.cumplida
            ? _flechasCircuitoAzul
            : (puntosAzul.length >= 6
                ? FiltroGpsKalman.generarFlechasRuta(puntosAzul, maxFlechas: 8)
                : const <({LatLng punto, double rumboGrados})>[]));

    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: SizedBox(
        height: 280,
        child: Stack(
          children: [
            FlutterMap(
              mapController: _mapController,
              options: MapOptions(
                initialCenter: _posFiltrada ?? RutaContinental.paradaAVilladela,
                initialZoom: 17.6,
                onMapReady: () {
                  _mapaListo = true;
                  if (mostrandoTrazaGrabada) {
                    _encuadrarPuntos(vuelta.trazaReal);
                  } else if (vuelta.estado == _EstadoVuelta.cumplida) {
                    _encuadrarPuntos([
                      ...circuito,
                      ...RutaContinental.rectanguloParadaA,
                      ...RutaContinental.rectanguloParadaB,
                    ]);
                  } else if (_posFiltrada != null) {
                    _mapController.move(_posFiltrada!, 17.8);
                  } else {
                    _mapController.fitCamera(
                      CameraFit.bounds(
                        bounds: LatLngBounds.fromPoints([
                          ...circuito,
                          ...RutaContinental.rectanguloParadaA,
                          ...RutaContinental.rectanguloParadaB,
                        ]),
                        padding: const EdgeInsets.all(36),
                      ),
                    );
                  }
                },
                onPositionChanged: (_, hasGesture) {
                  if (hasGesture && _seguirGps) {
                    setState(() => _seguirGps = false);
                  }
                },
              ),
              children: [
                // 1. Capa base gratuita HD (Esri Híbrido con nombres o OSM Calles)
                TileLayer(
                  urlTemplate: _satelite
                      ? 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'
                      : 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.sindicato.continental.trufi',
                  maxNativeZoom: 19,
                  maxZoom: 21,
                ),
                if (_satelite) ...[
                  TileLayer(
                    urlTemplate:
                        'https://server.arcgisonline.com/ArcGIS/rest/services/Reference/World_Transportation/MapServer/tile/{z}/{y}/{x}',
                    userAgentPackageName: 'com.sindicato.continental.trufi',
                    maxNativeZoom: 19,
                    maxZoom: 21,
                  ),
                  TileLayer(
                    urlTemplate:
                        'https://server.arcgisonline.com/ArcGIS/rest/services/Reference/World_Boundaries_and_Places/MapServer/tile/{z}/{y}/{x}',
                    userAgentPackageName: 'com.sindicato.continental.trufi',
                    maxNativeZoom: 19,
                    maxZoom: 21,
                  ),
                ],

                // 2. Trazado azul estilo Google Maps (sin líneas verdes/naranjas encima)
                PolylineLayer(
                  polylines: [
                    if (puntosAzul.length >= 2)
                      Polyline(
                        points: puntosAzul,
                        strokeWidth: 6.2,
                        color: const Color(0xFF1A73E8),
                        borderStrokeWidth: 2.2,
                        borderColor: const Color(0xFF0F3D91),
                        strokeCap: StrokeCap.round,
                        strokeJoin: StrokeJoin.round,
                      ),
                  ],
                ),

                // 3. Flechas direccionales azules limpias (espaciadas)
                if (flechasAzules.isNotEmpty)
                  MarkerLayer(
                    markers: [
                      for (final f in flechasAzules)
                        _marcadorFlechaRuta(
                          f.punto,
                          f.rumboGrados,
                          const Color(0xFF1A73E8),
                        ),
                    ],
                  ),

                // 4. Geocercas rectangulares oficiales (Parada A y Parada B)
                PolygonLayer(
                  polygons: [
                    Polygon(
                      points: RutaContinental.rectanguloParadaA,
                      color: (_enA
                              ? const Color(0xFF10B981)
                              : const Color(0xFF1A73E8))
                          .withValues(alpha: 0.25),
                      borderColor: _enA
                          ? const Color(0xFF10B981)
                          : const Color(0xFF1A73E8),
                      borderStrokeWidth: 2.6,
                    ),
                    Polygon(
                      points: RutaContinental.rectanguloParadaB,
                      color: (_enB ? const Color(0xFF10B981) : _kAmbar)
                          .withValues(alpha: 0.25),
                      borderColor: _enB ? const Color(0xFF10B981) : _kAmbar,
                      borderStrokeWidth: 2.6,
                    ),
                  ],
                ),

                // 5. Halo de precisión GPS
                if (_posFiltrada != null)
                  CircleLayer(
                    circles: [
                      CircleMarker(
                        point: _posFiltrada!,
                        radius: (_precisionM ?? 10.0).clamp(3.0, 30.0),
                        useRadiusInMeter: true,
                        color: const Color(0xFF4285F4).withValues(alpha: 0.14),
                        borderColor:
                            const Color(0xFF4285F4).withValues(alpha: 0.55),
                        borderStrokeWidth: 1.3,
                      ),
                    ],
                  ),

                // 6. Marcadores Parada A, Parada B y bolita/flecha azul Google Maps
                MarkerLayer(
                  markers: [
                    _marcadorParada(
                      RutaContinental.paradaAVilladela,
                      'A',
                      _kVerde,
                    ),
                    _marcadorParada(
                      RutaContinental.paradaBTeleferico,
                      'B',
                      _kAmbar,
                    ),
                    if (_posFiltrada != null)
                      Marker(
                        point: _posFiltrada!,
                        width: 82,
                        height: 82,
                        child: UbicacionAzul(
                          rumboGrados: _rumboGrados,
                          rumboListenable: _rumboNotifier,
                          rumboValido: _rumboValido,
                          enMovimiento: _velocidadKmh >= 4.0,
                          tamano: 82,
                          tamanoPunto: 19,
                        ),
                      ),
                  ],
                ),
              ],
            ),

            // Etiqueta de estado / evidencia GPS de la vuelta sobre el mapa
            Positioned(
              left: 10,
              top: 10,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: const [
                    BoxShadow(color: Colors.black26, blurRadius: 6),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      mostrandoTrazaGrabada
                          ? Icons.route_rounded
                          : _icono(vuelta.estado),
                      size: 14,
                      color: mostrandoTrazaGrabada ? _kAzul : color,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      mostrandoTrazaGrabada
                          ? 'Vuelta ${vuelta.numero} • Trazado GPS real'
                          : 'Vuelta ${vuelta.numero} • ${_texto(vuelta.estado)}',
                      style: TextStyle(
                        color: mostrandoTrazaGrabada ? _kAzul : color,
                        fontWeight: FontWeight.w800,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Botones de satélite / encuadrar ruta o traza de la vuelta
            Positioned(
              right: 10,
              top: 10,
              child: Column(
                children: [
                  Material(
                    color: Colors.white,
                    shape: const CircleBorder(),
                    elevation: 3,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () => setState(() => _satelite = !_satelite),
                      child: Padding(
                        padding: const EdgeInsets.all(9),
                        child: Icon(
                          _satelite
                              ? Icons.map_outlined
                              : Icons.satellite_alt_rounded,
                          size: 18,
                          color: _kVerde,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Material(
                    color: Colors.white,
                    shape: const CircleBorder(),
                    elevation: 3,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () {
                        if (!_mapaListo) return;
                        if (mostrandoTrazaGrabada) {
                          _encuadrarPuntos(vuelta.trazaReal);
                          return;
                        }
                        setState(() => _seguirGps = false);
                        _mapController.fitCamera(
                          CameraFit.bounds(
                            bounds: LatLngBounds.fromPoints([
                              ...circuito,
                              ...RutaContinental.rectanguloParadaA,
                              ...RutaContinental.rectanguloParadaB,
                            ]),
                            padding: const EdgeInsets.all(36),
                          ),
                        );
                      },
                      child: const Padding(
                        padding: EdgeInsets.all(9),
                        child: Icon(
                          Icons.zoom_out_map_rounded,
                          size: 18,
                          color: _kVerde,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Marker _marcadorFlechaRuta(LatLng punto, double rumboGrados, Color colorBorde) {
    return Marker(
      point: punto,
      width: 16,
      height: 16,
      child: IgnorePointer(
        child: Transform.rotate(
          angle: rumboGrados * math.pi / 180.0,
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.90),
              shape: BoxShape.circle,
              border: Border.all(color: colorBorde, width: 1.1),
            ),
            child: Icon(
              Icons.keyboard_arrow_up_rounded,
              color: colorBorde,
              size: 12,
            ),
          ),
        ),
      ),
    );
  }

  Marker _marcadorParada(LatLng punto, String etiqueta, Color color) {
    return Marker(
      point: punto,
      width: 34,
      height: 34,
      child: Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2.5),
          boxShadow: const [
            BoxShadow(
              color: Colors.black38,
              blurRadius: 6,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: Text(
          etiqueta,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w900,
            fontSize: 14,
          ),
        ),
      ),
    );
  }

  Widget _leyenda() {
    final sel = _vueltas[_seleccion.clamp(0, _vueltas.length - 1)];
    return Row(
      children: [
        Container(
          width: 20,
          height: 5,
          decoration: BoxDecoration(
            color: const Color(0xFF1A73E8),
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            'Trazado Vuelta ${sel.numero} (${_esSeguimientoRemoto ? _primerNombre : 'Tu GPS'})',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: _kMuted,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Container(
          width: 10,
          height: 10,
          decoration: const BoxDecoration(
            color: _kVerde,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 4),
        const Text(
          'Parada A',
          style: TextStyle(
            color: _kMuted,
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 10),
        Container(
          width: 10,
          height: 10,
          decoration: const BoxDecoration(
            color: _kAmbar,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 4),
        const Text(
          'Parada B',
          style: TextStyle(
            color: _kMuted,
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Resumen limpio de la vuelta: Fecha, Hora de inicio y Hora de finalización
  // ---------------------------------------------------------------------------
  Widget _resumenHorarioVuelta(_VueltaInfo vuelta) {
    final color = _color(vuelta.estado);
    final fechaStr = _fechaBonita(vuelta.fecha);
    final horaInicio = vuelta.horaSalida ?? '--:--';
    final horaFin = vuelta.horaLlegada ??
        (vuelta.estado == _EstadoVuelta.enCurso ? 'En curso' : '--:--');

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 1.4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Vuelta ${vuelta.numero} • ${_texto(vuelta.estado)}',
                style: const TextStyle(
                  color: _kTexto,
                  fontWeight: FontWeight.w800,
                  fontSize: 13.5,
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.calendar_today_rounded,
                      size: 12,
                      color: _kMuted,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      fechaStr,
                      style: const TextStyle(
                        color: _kTexto,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _cajaHoraVuelta(
                  icono: Icons.play_circle_outline_rounded,
                  etiqueta: 'Inicio',
                  hora: horaInicio,
                  color: _kAzul,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _cajaHoraVuelta(
                  icono: Icons.flag_circle_rounded,
                  etiqueta: 'Finalizó',
                  hora: horaFin,
                  color: color,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _cajaHoraVuelta({
    required IconData icono,
    required String etiqueta,
    required String hora,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(
        children: [
          Icon(icono, size: 20, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  etiqueta,
                  style: const TextStyle(
                    color: _kMuted,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  hora,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: color,
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
