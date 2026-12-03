import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/filtro_gps_kalman.dart';
import '../domain/ruta_continental.dart';
import 'actividad_movimiento_service.dart';
import 'asistencia_repo.dart';
import 'database_helper.dart';
import 'gps_service.dart';
import 'sesion_service.dart';
import 'supabase_sync_service.dart';
import 'traza_vuelta_service.dart';

/// Modelo de ubicación GPS recibida en tiempo real desde el celular de un conductor.
class UbicacionRemota {
  final String idConductor;
  final double lat;
  final double lon;
  final double velocidadKmh;
  final double precisionM;
  final double rumbo;
  final DateTime actualizadoEn;
  final int? vueltasHoy;
  final bool pasoPorParadaB;
  final String? horaSalidaActual;
  final String? horaPasoBActual;
  final double? distanciaVueltaActualM;

  const UbicacionRemota({
    required this.idConductor,
    required this.lat,
    required this.lon,
    required this.velocidadKmh,
    required this.precisionM,
    required this.rumbo,
    required this.actualizadoEn,
    this.vueltasHoy,
    this.pasoPorParadaB = false,
    this.horaSalidaActual,
    this.horaPasoBActual,
    this.distanciaVueltaActualM,
  });

  /// Se considera "EN VIVO" si el celular del conductor reportó en los últimos 90 segundos.
  bool get esReciente =>
      DateTime.now().toUtc().difference(actualizadoEn.toUtc()).inSeconds <= 90;

  /// Verdadero si el reporte GPS corresponde a la fecha de hoy (hora local).
  bool get esDeHoy {
    final loc = actualizadoEn.toLocal();
    final ahora = DateTime.now();
    return loc.year == ahora.year &&
        loc.month == ahora.month &&
        loc.day == ahora.day;
  }

  /// Texto amigable del tiempo transcurrido desde la última señal recibida.
  String get haceCuantoTexto {
    final seg = DateTime.now()
        .toUtc()
        .difference(actualizadoEn.toUtc())
        .inSeconds
        .clamp(0, 999999);
    if (seg < 5) return 'ahora';
    if (seg < 60) return 'hace ${seg}s';
    final min = seg ~/ 60;
    if (min < 60) return 'hace ${min}m';
    final hrs = min ~/ 60;
    return 'hace ${hrs}h';
  }
}

/// Servicio Singleton para transmitir y recibir la ubicación GPS en tiempo real
/// entre dispositivos mediante Supabase, incluso con la pantalla apagada o en otras apps
/// (usando ForegroundService + WakeLock en Android), además de contar automáticamente
/// las vueltas diarias (`Parada A -> Parada B -> Parada A`) en segundo plano.
class UbicacionVivoService {
  UbicacionVivoService._internal();
  static final UbicacionVivoService instance = UbicacionVivoService._internal();

  static const MethodChannel _canalSegundoPlano =
      MethodChannel('continental/segundo_plano');

  /// Notificador que incrementa cada vez que se completa una vuelta o cambia el paso por B.
  final ValueNotifier<int> vueltasActualizadasNotifier = ValueNotifier<int>(0);

  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 6)
    ..idleTimeout = const Duration(seconds: 12);

  StreamSubscription<Position>? _subGps;
  Timer? _timerRespaldo;
  String? _idConductorTransmitiendo;
  DateTime? _ultimoEnvio;
  bool _enviando = false;

  // Filtro Kalman cinemático + anti-teletransporte en origen
  final FiltroGpsKalman _kalmanEmisor = FiltroGpsKalman();
  LatLng? _ultimaPublicada;
  double _ultimoRumbo = 0.0;

  // Máquina de estados automática de vueltas diarias (A -> B -> A) y asistencia en segundo plano
  String _fechaVueltaActiva = '';
  int _vueltasHoyLocal = 0;
  bool _pasoPorParadaB = false;
  int _lecturasConsecutivasEnA = 0;
  int _lecturasConsecutivasEnB = 0;
  DateTime? _ultimaVueltaCompletadaEn;
  bool _procesandoEventoParada = false;

  // Grabación del trazado GPS real + horarios exactos de la vuelta en curso
  String? _horaSalidaVuelta;
  String? _horaPasoBVuelta;
  final List<LatLng> _trazaVueltaActual = [];
  double _distanciaVueltaActualM = 0.0;
  DateTime? _ultimoGuardadoTrazaPrefs;

  int get vueltasHoyLocal => _vueltasHoyLocal;
  bool get pasoPorParadaBLocal => _pasoPorParadaB;
  bool get estaTransmitiendo => _idConductorTransmitiendo != null;
  String? get horaSalidaActualLocal => _horaSalidaVuelta;
  String? get horaPasoBActualLocal => _horaPasoBVuelta;
  List<LatLng> get trazaActualLocal => List.unmodifiable(_trazaVueltaActual);
  double get distanciaVueltaActualLocalM => _distanciaVueltaActualM;

  static String claveParaConductor(String idConductor) =>
      'gps_vivo_$idConductor';

  String _hoyIso() => DateTime.now().toIso8601String().substring(0, 10);

  String _horaActualHHmm() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _cargarEstadoVueltasHoy(String idConductor) async {
    final hoy = _hoyIso();
    _fechaVueltaActiva = hoy;
    try {
      final vueltasBd = await DatabaseHelper.instance.vueltasDetalle(
        idConductor: idConductor,
        fecha: hoy,
      );
      _vueltasHoyLocal = vueltasBd.length;
    } catch (_) {}

    try {
      final prefs = await SharedPreferences.getInstance();
      final fechaGuardada = prefs.getString('vuelta_fecha_$idConductor');
      if (fechaGuardada == hoy) {
        _pasoPorParadaB = prefs.getBool('vuelta_paso_b_$idConductor') ?? false;
        _horaSalidaVuelta = prefs.getString('vuelta_hora_salida_$idConductor');
        _horaPasoBVuelta = prefs.getString('vuelta_hora_paso_b_$idConductor');
        _distanciaVueltaActualM =
            prefs.getDouble('vuelta_dist_m_$idConductor') ?? 0.0;
        _trazaVueltaActual.clear();
        final trazaJson = prefs.getString('vuelta_traza_$idConductor');
        if (trazaJson != null && trazaJson.isNotEmpty) {
          final raw = jsonDecode(trazaJson);
          if (raw is List) {
            for (final item in raw) {
              if (item is List && item.length >= 2) {
                final lat = (item[0] as num?)?.toDouble();
                final lon = (item[1] as num?)?.toDouble();
                if (lat != null && lon != null) {
                  _trazaVueltaActual.add(LatLng(lat, lon));
                }
              }
            }
          }
        }
      } else {
        _pasoPorParadaB = false;
        _horaSalidaVuelta = null;
        _horaPasoBVuelta = null;
        _distanciaVueltaActualM = 0.0;
        _trazaVueltaActual.clear();
        await _persistirEstadoVueltaEnCurso(idConductor, forzar: true);
      }
    } catch (_) {}
    vueltasActualizadasNotifier.value++;
  }

  Future<void> _persistirEstadoVueltaEnCurso(
    String idConductor, {
    bool forzar = false,
  }) async {
    final ahora = DateTime.now();
    if (!forzar &&
        _ultimoGuardadoTrazaPrefs != null &&
        ahora.difference(_ultimoGuardadoTrazaPrefs!).inSeconds < 10) {
      return;
    }
    _ultimoGuardadoTrazaPrefs = ahora;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('vuelta_fecha_$idConductor', _hoyIso());
      await prefs.setBool('vuelta_paso_b_$idConductor', _pasoPorParadaB);
      if (_horaSalidaVuelta != null && _horaSalidaVuelta!.isNotEmpty) {
        await prefs.setString(
          'vuelta_hora_salida_$idConductor',
          _horaSalidaVuelta!,
        );
      } else {
        await prefs.remove('vuelta_hora_salida_$idConductor');
      }
      if (_horaPasoBVuelta != null && _horaPasoBVuelta!.isNotEmpty) {
        await prefs.setString(
          'vuelta_hora_paso_b_$idConductor',
          _horaPasoBVuelta!,
        );
      } else {
        await prefs.remove('vuelta_hora_paso_b_$idConductor');
      }
      await prefs.setDouble(
        'vuelta_dist_m_$idConductor',
        _distanciaVueltaActualM,
      );
      final compactos =
          TrazaVuelta.compactarPuntos(_trazaVueltaActual, maxPuntos: 500);
      await prefs.setString(
        'vuelta_traza_$idConductor',
        jsonEncode([
          for (final p in compactos)
            [
              double.parse(p.latitude.toStringAsFixed(5)),
              double.parse(p.longitude.toStringAsFixed(5)),
            ],
        ]),
      );
    } catch (_) {}
  }

  /// Lanza automáticamente los diálogos oficiales de 1 toque en Android:
  /// - Ignorar optimización de batería ("Sin restricciones").
  /// - Notificaciones (Android 13+).
  /// - Ubicación "Todo el tiempo" (se solicita solo la primera vez para no molestar).
  Future<void> _solicitarPermisosSegundoPlanoAndroid() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final yaPidioBgLoc =
          prefs.getBool('permiso_ubicacion_fondo_solicitado_v1') ?? false;
      final bateriaYaOk = await _canalSegundoPlano
          .invokeMethod<bool>('configurarSegundoPlano', {
        'solicitarUbicacionFondo': !yaPidioBgLoc,
      });
      if (!yaPidioBgLoc && bateriaYaOk == true) {
        await prefs.setBool('permiso_ubicacion_fondo_solicitado_v1', true);
      }
    } catch (_) {}
  }

  /// Inicia la transmisión automática del GPS real en primer y segundo plano (pantalla apagada /
  /// WhatsApp / Facebook) si la sesión activa pertenece a un conductor.
  Future<void> iniciarTransmisionSiEsConductor() async {
    final idCond = SesionService.instance.idConductor;
    if (idCond == null || idCond.isEmpty) {
      detenerTransmision();
      return;
    }

    if (_idConductorTransmitiendo == idCond && _subGps != null) {
      return;
    }

    detenerTransmision();
    _idConductorTransmitiendo = idCond;

    try {
      final tienePermiso = await GpsService.instance.verificarPermisos();
      if (!tienePermiso) return;

      await _cargarEstadoVueltasHoy(idCond);

      // Activar ForegroundService + WakeLock para que Android NO congele el GPS al apagar
      // la pantalla o cambiar a WhatsApp / Facebook.
      GpsService.instance.configurarModoSegundoPlano(true);

      // Solicitar automáticamente los popups de 1 toque de Android (batería sin restricciones,
      // notificaciones y ubicación todo el tiempo la primera vez) para que el usuario no busque en Ajustes.
      unawaited(_solicitarPermisosSegundoPlanoAndroid());

      // Iniciar detección nativa de actividad física (STILL / WALKING / IN_VEHICLE)
      unawaited(ActividadMovimientoService.instance.iniciar());

      // Enviar lectura inicial rápida
      GpsService.instance
          .obtenerPosicionActual(timeout: const Duration(seconds: 5))
          .then((pos) {
        if (pos != null && _idConductorTransmitiendo == idCond) {
          _publicarPosicion(idCond, pos, forzar: true);
        }
      }).catchError((_) {});

      // Escuchar cambios en vivo del stream GPS compartido con ForegroundService activo
      _subGps = GpsService.instance
          .obtenerStreamPosicion(distanceFilterM: 0, usarForeground: true)
          .listen(
        (pos) {
          if (_idConductorTransmitiendo == idCond) {
            _publicarPosicion(idCond, pos);
          }
        },
        onError: (_) {},
      );

      // Respaldo periódico cada 5 segundos: mantiene el latido en vivo incluso detenido
      _timerRespaldo = Timer.periodic(const Duration(seconds: 5), (_) async {
        if (_idConductorTransmitiendo != idCond) return;
        try {
          final fresca = GpsService.instance.obtenerUltimaPosicionFresca(
            maxEdad: const Duration(seconds: 12),
          );
          if (fresca != null) {
            await _publicarPosicion(idCond, fresca);
            return;
          }
          final pos = await GpsService.instance.obtenerPosicionActual(
            timeout: const Duration(seconds: 4),
          );
          if (pos != null && _idConductorTransmitiendo == idCond) {
            await _publicarPosicion(idCond, pos);
          }
        } catch (_) {}
      });
    } catch (e) {
      debugPrint('UbicacionVivoService: error al iniciar transmisión: $e');
    }
  }

  /// Detiene la transmisión GPS y apaga el ForegroundService (al cerrar sesión o cambiar de rol).
  void detenerTransmision() {
    _subGps?.cancel();
    _subGps = null;
    _timerRespaldo?.cancel();
    _timerRespaldo = null;
    _idConductorTransmitiendo = null;
    _ultimoEnvio = null;
    _ultimaPublicada = null;
    _ultimoRumbo = 0.0;
    _lecturasConsecutivasEnA = 0;
    _lecturasConsecutivasEnB = 0;
    _pasoPorParadaB = false;
    _vueltasHoyLocal = 0;
    _ultimaVueltaCompletadaEn = null;
    _horaSalidaVuelta = null;
    _horaPasoBVuelta = null;
    _trazaVueltaActual.clear();
    _distanciaVueltaActualM = 0.0;
    _ultimoGuardadoTrazaPrefs = null;
    _kalmanEmisor.reiniciar();
    GpsService.instance.configurarModoSegundoPlano(false);
  }

  /// Evalúa en segundo plano si el conductor pisó Parada A o Parada B para:
  /// 1. Marcar paso por Parada B (Teleférico Amarillo - Mirador).
  /// 2. Al regresar y pisar Parada A (Cruce Villadela), registrar automáticamente la vuelta del día.
  /// 3. Registrar asistencia automática si aún no la marcó hoy.
  Future<void> _evaluarParadasYVueltasEnSegundoPlano(
    String idConductor,
    LatLng punto,
    double accuracyM,
  ) async {
    if (_procesandoEventoParada) return;

    final hoy = _hoyIso();
    if (_fechaVueltaActiva != hoy) {
      await _cargarEstadoVueltasHoy(idConductor);
    }

    if (accuracyM <= 0 || accuracyM > 28.0) return;

    final enA = RutaContinental.estaEnZonaParadaA(punto);
    final enB = RutaContinental.estaEnZonaParadaB(punto);

    // Registrar punto real en el trazado de la vuelta en curso (cada >= 20 m, sin saltos imposibles)
    if (_trazaVueltaActual.isEmpty) {
      _trazaVueltaActual.add(punto);
      _horaSalidaVuelta ??= _horaActualHHmm();
      unawaited(_persistirEstadoVueltaEnCurso(idConductor));
    } else {
      final distUltimo =
          FiltroGpsKalman.distanciaMetros(_trazaVueltaActual.last, punto);
      if (distUltimo >= 20.0 && distUltimo <= 350.0) {
        _trazaVueltaActual.add(punto);
        _distanciaVueltaActualM += distUltimo;
        if (_trazaVueltaActual.length > 650) {
          final compacta =
              TrazaVuelta.compactarPuntos(_trazaVueltaActual, maxPuntos: 500);
          _trazaVueltaActual
            ..clear()
            ..addAll(compacta);
        }
        unawaited(_persistirEstadoVueltaEnCurso(idConductor));
      }
    }

    if (enB) {
      _lecturasConsecutivasEnB++;
      _lecturasConsecutivasEnA = 0;
      if (_lecturasConsecutivasEnB >= 2 && !_pasoPorParadaB) {
        _pasoPorParadaB = true;
        _horaPasoBVuelta = _horaActualHHmm();
        if (_trazaVueltaActual.isEmpty ||
            FiltroGpsKalman.distanciaMetros(_trazaVueltaActual.last, punto) >=
                5.0) {
          _trazaVueltaActual.add(punto);
        }
        await _persistirEstadoVueltaEnCurso(idConductor, forzar: true);
        vueltasActualizadasNotifier.value++;
      }
      return;
    }

    if (enA) {
      _lecturasConsecutivasEnA++;
      _lecturasConsecutivasEnB = 0;
      if (_lecturasConsecutivasEnA < 2) return;

      _procesandoEventoParada = true;
      try {
        // 1. Registrar asistencia automática si aún no marcó hoy y la señal es limpia (<= 18 m)
        if (accuracyM <= 18.0) {
          final asistHoy = await AsistenciaRepo.instance
              .obtenerAsistenciaHoy(idConductor, hoy);
          if (asistHoy == null) {
            final puntoAsist =
                await DatabaseHelper.instance.obtenerPuntoAsistencia();
            final idPunto = puntoAsist?['id_punto']?.toString() ?? '';
            if (idPunto.isNotEmpty) {
              await AsistenciaRepo.instance.registrarAsistenciaGps(
                idConductor: idConductor,
                idPunto: idPunto,
                latitud: punto.latitude,
                longitud: punto.longitude,
                precisionM: accuracyM,
                distanciaM: 0.0,
                esMock: false,
                horaSateliteConfiable: true,
              );
              vueltasActualizadasNotifier.value++;
            }
          }
        }

        // 2. Si aún no pasó por Parada B, mantener limpio el punto y hora real de salida en A
        if (!_pasoPorParadaB) {
          _horaSalidaVuelta = _horaActualHHmm();
          _horaPasoBVuelta = null;
          _distanciaVueltaActualM = 0.0;
          _trazaVueltaActual
            ..clear()
            ..add(punto);
          await _persistirEstadoVueltaEnCurso(idConductor, forzar: true);
        }

        // 3. Si ya pasó por Parada B (Teleférico), completar vuelta y guardar trazado GPS real
        final ahoraLocal = DateTime.now();
        final pasoCooldown = _ultimaVueltaCompletadaEn == null ||
            ahoraLocal.difference(_ultimaVueltaCompletadaEn!).inSeconds >= 120;
        if (_pasoPorParadaB && pasoCooldown) {
          if (_trazaVueltaActual.isNotEmpty) {
            final dFin =
                FiltroGpsKalman.distanciaMetros(_trazaVueltaActual.last, punto);
            if (dFin >= 5.0 && dFin <= 350.0) {
              _trazaVueltaActual.add(punto);
              _distanciaVueltaActualM += dFin;
            }
          } else {
            _trazaVueltaActual.add(punto);
          }

          final vueltaCreada = await DatabaseHelper.instance.registrarVuelta(
            idConductor: idConductor,
          );
          final idVuelta = vueltaCreada['id_vuelta']?.toString() ?? '';
          final horaLlegada =
              vueltaCreada['hora']?.toString() ?? _horaActualHHmm();
          final fechaVuelta = vueltaCreada['fecha']?.toString() ?? hoy;

          if (idVuelta.isNotEmpty) {
            await TrazaVueltaService.instance.guardarTraza(
              TrazaVuelta(
                idVuelta: idVuelta,
                idConductor: idConductor,
                fecha: fechaVuelta,
                horaSalida: _horaSalidaVuelta,
                horaPasoB: _horaPasoBVuelta,
                horaLlegada: horaLlegada,
                distanciaM: _distanciaVueltaActualM,
                puntos: List<LatLng>.from(_trazaVueltaActual),
              ),
            );
          }

          _ultimaVueltaCompletadaEn = ahoraLocal;
          _pasoPorParadaB = false;
          _horaSalidaVuelta = horaLlegada;
          _horaPasoBVuelta = null;
          _distanciaVueltaActualM = 0.0;
          _trazaVueltaActual
            ..clear()
            ..add(punto);
          await _persistirEstadoVueltaEnCurso(idConductor, forzar: true);

          final vueltasBd = await DatabaseHelper.instance.vueltasDetalle(
            idConductor: idConductor,
            fecha: hoy,
          );
          _vueltasHoyLocal = vueltasBd.length;
          vueltasActualizadasNotifier.value++;
          // Empujar inmediatamente a Supabase para que Superadmin/Supervisor lo vea al instante
          unawaited(
            SupabaseSyncService.instance.sincronizarAhora(forzarPull: false),
          );
        }
      } catch (e) {
        debugPrint('UbicacionVivoService: error evaluando vuelta/asistencia: $e');
      } finally {
        _procesandoEventoParada = false;
      }
      return;
    }

    _lecturasConsecutivasEnA = 0;
    _lecturasConsecutivasEnB = 0;
  }

  /// Publica la coordenada GPS estabilizada (Kalman cinemático + Map Matching suave)
  /// junto con el estado de vueltas del día directamente en Supabase (UPSERT liviano).
  Future<void> _publicarPosicion(
    String idConductor,
    Position pos, {
    bool forzar = false,
  }) async {
    if (_enviando) return;
    final ahora = DateTime.now().toUtc();
    final enMovimientoRapido = pos.speed >= 0.8;
    final intervaloMs = enMovimientoRapido ? 1200 : 2500;
    if (!forzar &&
        _ultimoEnvio != null &&
        ahora.difference(_ultimoEnvio!).inMilliseconds < intervaloMs) {
      return;
    }

    // 1. Estabilizar coordenada con Filtro Kalman cinemático + Activity Recognition + Anti-teletransporte
    final cruda = LatLng(pos.latitude, pos.longitude);
    final enParada = (RutaContinental.estaEnZonaParadaA(cruda) ||
            RutaContinental.estaEnZonaParadaB(cruda)) &&
        pos.accuracy <= 18.0;
    final actividad = ActividadMovimientoService.instance;
    final rumboPos = (pos.heading.isFinite && pos.heading >= 0)
        ? pos.heading
        : (_ultimoRumbo > 0 ? _ultimoRumbo : null);
    LatLng filtrada = _kalmanEmisor.procesar(
      cruda,
      accuracyM: pos.accuracy,
      velocidadMs: pos.speed.isFinite && pos.speed > 0 ? pos.speed : 0.0,
      tiempo: ahora,
      rumboGrados: rumboPos,
      sensorQuieto: actividad.estaQuietoConfirmado,
      sensorEnMovimiento: actividad.estaEnMovimientoConfirmado,
      forzarEnParada: enParada,
    );
    if (_kalmanEmisor.ultimoFueRechazado && !forzar) {
      return;
    }

    // 2. Map Matching simplificado sobre la polilínea oficial (solo circulando >= 10 km/h)
    final velMs = pos.speed.isFinite && pos.speed >= 0.9 ? pos.speed : 0.0;
    final circulandoEnVehiculo = velMs >= 2.8;
    final mapMatch = FiltroGpsKalman.evaluarYProyectarEnRuta(
      filtrada,
      RutaContinental.circuitoCompleto,
      toleranciaPegadoM: 15.0,
      umbralDesvioM: 20.0,
      fuerza: 0.85,
    );
    if (circulandoEnVehiculo && !enParada && mapMatch.pegadoARuta) {
      filtrada = mapMatch.posicionAjustada;
    }

    // 3. Evaluar en segundo plano el paso por Parada A / Parada B para contar vueltas del día
    await _evaluarParadasYVueltasEnSegundoPlano(
      idConductor,
      filtrada,
      pos.accuracy,
    );

    // 4. Calcular velocidad real y rumbo suave sin saltos en reposo
    final despM = _ultimaPublicada == null
        ? 0.0
        : FiltroGpsKalman.distanciaMetros(_ultimaPublicada!, filtrada);
    final velKmh = (velMs >= 0.9 && despM >= 2.0) ? (velMs * 3.6) : 0.0;

    if (despM >= 3.0) {
      _ultimoRumbo =
          FiltroGpsKalman.calcularRumboGrados(_ultimaPublicada!, filtrada);
    } else if (velMs >= 1.2 && pos.heading.isFinite && pos.heading >= 0) {
      _ultimoRumbo = pos.heading;
    }
    _ultimaPublicada = filtrada;

    _enviando = true;
    _ultimoEnvio = ahora;
    try {
      final nowIso = ahora.toIso8601String();
      final payloadJson = jsonEncode({
        'lat': filtrada.latitude,
        'lon': filtrada.longitude,
        'vel': double.parse(velKmh.toStringAsFixed(1)),
        'acc': double.parse(pos.accuracy.toStringAsFixed(1)),
        'hdg': double.parse(_ultimoRumbo.toStringAsFixed(1)),
        'act': actividad.estadoActual.name,
        'dist_ruta': double.parse(mapMatch.distanciaRutaMetros.toStringAsFixed(1)),
        'vueltas_hoy': _vueltasHoyLocal,
        'paso_b': _pasoPorParadaB,
        if (_horaSalidaVuelta != null) 'hora_salida': _horaSalidaVuelta,
        if (_horaPasoBVuelta != null) 'hora_paso_b': _horaPasoBVuelta,
        'dist_vuelta_m': _distanciaVueltaActualM.round(),
        'ts': nowIso,
      });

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

      final body = jsonEncode({
        'clave': claveParaConductor(idConductor),
        'valor': payloadJson,
        'descripcion': 'Ubicación GPS en vivo del conductor',
        'created_at': nowIso,
        'updated_at': nowIso,
        'sincronizado': 1,
      });
      req.add(utf8.encode(body));
      final resp = await req.close().timeout(const Duration(seconds: 6));
      await resp.drain<void>();
    } catch (_) {
      // Silencioso si el celular pierde señal momentáneamente
    } finally {
      _enviando = false;
    }
  }

  /// Consulta en Supabase la última ubicación GPS en vivo reportada por el celular de [idConductor].
  Future<UbicacionRemota?> obtenerUbicacionConductor(String idConductor) async {
    try {
      final clave = Uri.encodeQueryComponent(claveParaConductor(idConductor));
      final uri = Uri.parse(
        '${SupabaseSyncService.supabaseUrl}/rest/v1/configuracion?clave=eq.$clave&select=valor,updated_at&limit=1',
      );
      final req = await _http.getUrl(uri);
      req.headers.set('apikey', SupabaseSyncService.supabaseAnonKey);
      req.headers.set(
        'Authorization',
        'Bearer ${SupabaseSyncService.supabaseAnonKey}',
      );
      final resp = await req.close().timeout(const Duration(seconds: 6));
      final texto = await utf8.decodeStream(resp);
      if (resp.statusCode != 200) return null;

      final lista = jsonDecode(texto);
      if (lista is! List || lista.isEmpty) return null;

      final fila = lista.first as Map<String, dynamic>;
      final valorStr = fila['valor']?.toString();
      if (valorStr == null || valorStr.isEmpty) return null;

      final data = jsonDecode(valorStr) as Map<String, dynamic>;
      final lat = (data['lat'] as num?)?.toDouble();
      final lon = (data['lon'] as num?)?.toDouble();
      if (lat == null || lon == null) return null;

      final tsStr = data['ts']?.toString() ?? fila['updated_at']?.toString();
      final ts = (tsStr != null ? DateTime.tryParse(tsStr) : null) ??
          DateTime.now().toUtc();

      return UbicacionRemota(
        idConductor: idConductor,
        lat: lat,
        lon: lon,
        velocidadKmh: (data['vel'] as num?)?.toDouble() ?? 0.0,
        precisionM: (data['acc'] as num?)?.toDouble() ?? 10.0,
        rumbo: (data['hdg'] as num?)?.toDouble() ?? 0.0,
        actualizadoEn: ts,
        vueltasHoy: (data['vueltas_hoy'] as num?)?.toInt(),
        pasoPorParadaB: data['paso_b'] == true,
        horaSalidaActual: data['hora_salida']?.toString(),
        horaPasoBActual: data['hora_paso_b']?.toString(),
        distanciaVueltaActualM: (data['dist_vuelta_m'] as num?)?.toDouble(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Consulta en UNA sola petición liviana todas las ubicaciones GPS en vivo
  /// de conductores reportados en Supabase (`gps_vivo_%`).
  /// Cuando [soloEnLinea] es true (por defecto), devuelve únicamente los conductores
  /// con señal activa en los últimos 90 segundos, ignorando desconectados.
  Future<List<UbicacionRemota>> obtenerConductoresEnLinea({
    bool soloEnLinea = true,
  }) async {
    try {
      final uri = Uri.parse(
        '${SupabaseSyncService.supabaseUrl}/rest/v1/configuracion?clave=like.gps_vivo_%25&select=clave,valor,updated_at',
      );
      final req = await _http.getUrl(uri);
      req.headers.set('apikey', SupabaseSyncService.supabaseAnonKey);
      req.headers.set(
        'Authorization',
        'Bearer ${SupabaseSyncService.supabaseAnonKey}',
      );
      final resp = await req.close().timeout(const Duration(seconds: 6));
      final texto = await utf8.decodeStream(resp);
      if (resp.statusCode != 200) return const [];

      final lista = jsonDecode(texto);
      if (lista is! List) return const [];

      final resultado = <UbicacionRemota>[];
      for (final item in lista) {
        if (item is! Map<String, dynamic>) continue;
        final clave = item['clave']?.toString() ?? '';
        if (!clave.startsWith('gps_vivo_')) continue;
        final idCond = clave.substring('gps_vivo_'.length).trim();
        if (idCond.isEmpty) continue;

        final valorStr = item['valor']?.toString();
        if (valorStr == null || valorStr.isEmpty) continue;

        try {
          final data = jsonDecode(valorStr) as Map<String, dynamic>;
          final lat = (data['lat'] as num?)?.toDouble();
          final lon = (data['lon'] as num?)?.toDouble();
          if (lat == null || lon == null) continue;

          final tsStr =
              data['ts']?.toString() ?? item['updated_at']?.toString();
          final ts = (tsStr != null ? DateTime.tryParse(tsStr) : null) ??
              DateTime.now().toUtc();

          final u = UbicacionRemota(
            idConductor: idCond,
            lat: lat,
            lon: lon,
            velocidadKmh: (data['vel'] as num?)?.toDouble() ?? 0.0,
            precisionM: (data['acc'] as num?)?.toDouble() ?? 10.0,
            rumbo: (data['hdg'] as num?)?.toDouble() ?? 0.0,
            actualizadoEn: ts,
            vueltasHoy: (data['vueltas_hoy'] as num?)?.toInt(),
            pasoPorParadaB: data['paso_b'] == true,
            horaSalidaActual: data['hora_salida']?.toString(),
            horaPasoBActual: data['hora_paso_b']?.toString(),
            distanciaVueltaActualM:
                (data['dist_vuelta_m'] as num?)?.toDouble(),
          );
          if (!soloEnLinea || u.esReciente) {
            resultado.add(u);
          }
        } catch (_) {}
      }

      resultado.sort((a, b) => b.actualizadoEn.compareTo(a.actualizadoEn));
      return resultado;
    } catch (_) {
      return const [];
    }
  }

  /// Consulta directamente en Supabase cuántas vueltas tiene registradas hoy [idConductor]
  /// (útil para el panel en vivo del Supervisor / Superadmin / Inspector / Admin).
  Future<int?> obtenerVueltasHoyRemoto(String idConductor) async {
    final detalle = await obtenerVueltasFechaRemoto(idConductor);
    return detalle?.length;
  }

  /// Consulta directamente en Supabase el detalle de vueltas registradas en [fecha] (por defecto hoy)
  /// para [idConductor], ordenadas cronológicamente.
  Future<List<Map<String, dynamic>>?> obtenerVueltasFechaRemoto(
    String idConductor, {
    String? fecha,
  }) async {
    try {
      final fechaFiltro =
          (fecha != null && fecha.trim().length >= 10) ? fecha.trim().substring(0, 10) : _hoyIso();
      final idEnc = Uri.encodeQueryComponent(idConductor);
      final uri = Uri.parse(
        '${SupabaseSyncService.supabaseUrl}/rest/v1/vueltas?id_conductor=eq.$idEnc&fecha=eq.$fechaFiltro&select=id_vuelta,hora,tipo,id_asistencia,fecha,created_at&order=created_at.asc',
      );
      final req = await _http.getUrl(uri);
      req.headers.set('apikey', SupabaseSyncService.supabaseAnonKey);
      req.headers.set(
        'Authorization',
        'Bearer ${SupabaseSyncService.supabaseAnonKey}',
      );
      final resp = await req.close().timeout(const Duration(seconds: 6));
      final texto = await utf8.decodeStream(resp);
      if (resp.statusCode != 200) return null;
      final lista = jsonDecode(texto);
      if (lista is List) {
        return lista.whereType<Map<String, dynamic>>().toList();
      }
      return null;
    } catch (_) {
      return null;
    }
  }
}
