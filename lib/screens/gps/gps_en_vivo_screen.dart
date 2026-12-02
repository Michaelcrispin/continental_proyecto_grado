// lib/screens/gps/gps_en_vivo_screen.dart
//
// Pantalla de monitoreo GPS en tiempo real (100% GPS real y datos reales de SQLite, sin simulaciones):
//  - Lee conductores, asistencias, vueltas y sanciones reales desde SQLite.
//  - Usa exclusivamente el chip GPS físico del dispositivo (Geolocator) para posición, velocidad, precisión y distancias.
//  - Geocercas rectangulares en Parada A y Parada B sobre la calle configurada en RutaContinental.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../../core/filtro_gps_kalman.dart';
import '../../domain/reglas_asistencia.dart';
import '../../domain/ruta_continental.dart';
import '../../services/actividad_movimiento_service.dart';
import '../../services/asistencia_repo.dart';
import '../../services/database_helper.dart';
import '../../services/gps_service.dart';
import '../../services/sesion_service.dart';
import '../../services/supabase_sync_service.dart';
import '../../services/ubicacion_vivo_service.dart';
import '../../widgets/ubicacion_azul.dart';

// ---------- Paleta Corporativa Sindicato Continental ----------
const _kVerdeContinental = Color(0xFF02634C);
const _kVerdeOscuro = Color(0xFF064E3B);
const _kVerdeBorde = Color(0xFFA7F3D0);
const _kVerdeActivo = Color(0xFF10B981);
const _kParadaA = Color(0xFF02634C);
const _kParadaB = Color(0xFFD97706);
const _kTextoOscuro = Color(0xFF0F172A);
const _kTextoMuted = Color(0xFF64748B);
const _kDentro = Color(0xFF10B981);

enum _Estilo { hibrido, calles, oscuro }

/// Modelo que representa el estado real en SQLite de un conductor del sindicato.
class _VehiculoFlota {
  final String idConductor;
  final String nombre;
  final String unidad;
  final String placa;
  final String foto;
  String estadoAsistencia; // 'tiempo' | 'tardanza' | 'falta'
  String horaMarcacion;
  LatLng? posicionRegistrada;
  int vueltasHoy;
  int vueltasCastigoCumplidas;
  int metaVueltasCastigo;

  _VehiculoFlota({
    required this.idConductor,
    required this.nombre,
    required this.unidad,
    required this.placa,
    this.foto = '',
    required this.estadoAsistencia,
    required this.horaMarcacion,
    this.posicionRegistrada,
    this.vueltasHoy = 0,
    this.vueltasCastigoCumplidas = 0,
    this.metaVueltasCastigo = 0,
  });

  String get primerNombre {
    final partes = nombre.trim().split(RegExp(r'\s+'));
    return partes.isNotEmpty ? partes.first : 'Conductor';
  }
}

class _Parada {
  final String id;
  final String nombre;
  final String etiqueta; // 'A' o 'B'
  final LatLng punto;
  final double radio;
  final Color color;

  const _Parada({
    required this.id,
    required this.nombre,
    required this.etiqueta,
    required this.punto,
    required this.radio,
    required this.color,
  });
}

/// Estado Dentro/Fuera estricto respecto al rectángulo del punto de control.
class _Geocerca {
  bool dentro = false;

  void actualizar({
    required double distancia,
    required double accuracy,
    required double radio,
  }) {
    dentro = distancia <= 0.5;
  }
}

/// Estado de interpolación (desde -> hasta) para deslizar suavemente cada vehículo en línea.
class _PoseFlotaAnimada {
  LatLng desde;
  LatLng hasta;
  double rumboDesde;
  double rumboHasta;
  UbicacionRemota ubicacion;

  _PoseFlotaAnimada({
    required this.desde,
    required this.hasta,
    required this.rumboDesde,
    required this.rumboHasta,
    required this.ubicacion,
  });

  LatLng posicionEn(double t) => LatLng(
        desde.latitude + (hasta.latitude - desde.latitude) * t,
        desde.longitude + (hasta.longitude - desde.longitude) * t,
      );

  double rumboEn(double t) => (rumboDesde + (rumboHasta - rumboDesde) * t) % 360;
}

/// Snapshot visual liviano de un conductor en línea (repintado aislado sin reconstruir el mapa).
class _PoseFlotaVisual {
  final String idConductor;
  final LatLng posicion;
  final double rumboGrados;
  final double velocidadKmh;
  final UbicacionRemota ubicacion;

  const _PoseFlotaVisual({
    required this.idConductor,
    required this.posicion,
    required this.rumboGrados,
    required this.velocidadKmh,
    required this.ubicacion,
  });
}

class GpsEnVivoScreen extends StatefulWidget {
  final Map<String, dynamic>? conductorMonitoreado;
  const GpsEnVivoScreen({super.key, this.conductorMonitoreado});

  @override
  State<GpsEnVivoScreen> createState() => _GpsEnVivoScreenState();
}

class _GpsEnVivoScreenState extends State<GpsEnVivoScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  final MapController _map = MapController();
  late final AnimationController _pulso;
  // Controlador de interpolación suave a 60 fps (estilo Uber / Google Maps) entre coordenadas GPS
  // Nullable para que nunca lance LateInitializationError incluso tras un Hot Reload con la pantalla abierta
  AnimationController? _animMarcador;
  LatLng? _animDesde;
  LatLng? _animHasta;
  final ValueNotifier<LatLng?> _posAnimadaNotifier = ValueNotifier<LatLng?>(null);

  // Motor ultraliviano de Flota En Línea: 1 solo AnimationController + 1 sola consulta cada 2.5 s
  AnimationController? _animFlota;
  Timer? _timerFlotaEnLinea;
  bool _consultandoFlota = false;
  bool _primerEncuadreFlota = false;
  bool _appEnSegundoPlano = false;
  final Map<String, _PoseFlotaAnimada> _posesFlota = {};
  List<UbicacionRemota> _enLineaActual = const [];
  final ValueNotifier<Map<String, _PoseFlotaVisual>> _flotaAnimadaNotifier =
      ValueNotifier<Map<String, _PoseFlotaVisual>>(const {});

  // Filtro Kalman para estabilizar tanto el seguimiento remoto como el GPS local
  final FiltroGpsKalman _kalman = FiltroGpsKalman();
  StreamSubscription<Position>? _subGps;
  StreamSubscription<CompassEvent>? _subBrujula;
  Timer? _timerRefrescoGps;
  Timer? _timerSeguimientoRemoto;

  // Ubicación recibida en tiempo real desde el celular del conductor monitoreado (vía Supabase)
  UbicacionRemota? _ubicacionRemota;
  bool _primerCentradoRemoto = false;
  int? _vueltasRemotasHoy;
  int _ticksRemotos = 0;

  /// Verdadero cuando un directivo (Superadmin/Inspector/Admin/Supervisor) abre
  /// el monitoreo general de GPS en Vivo sin haber fijado un conductor específico:
  /// muestra únicamente a los conductores EN LÍNEA moviéndose suavemente en tiempo real.
  bool get _modoFlotaEnLinea =>
      !SesionService.instance.esConductor &&
      widget.conductorMonitoreado == null;

  String? get _idConductorObjetivo =>
      widget.conductorMonitoreado?['id_conductor']?.toString() ??
      _vehiculoSeleccionado?.idConductor;

  /// Verdadero cuando un directivo (Superadmin/Inspector/Admin/Supervisor) está viendo
  /// la ubicación real del celular de otro conductor en tiempo real.
  bool get _esSeguimientoRemoto {
    if (_modoFlotaEnLinea) return _vehiculoSeleccionado != null;
    final idObj = _idConductorObjetivo;
    if (idObj == null || idObj.isEmpty) return false;
    final miId = SesionService.instance.idConductor;
    return miId == null || miId.isEmpty || miId != idObj;
  }

  // Rumbo del visor (brújula)
  double _rumboGrados = 0;
  final ValueNotifier<double> _rumboNotifier = ValueNotifier<double>(0);
  bool _rumboValido = false;
  bool _brujulaDisponible = false;

  // Paradas y Geocercas inicializadas con las coordenadas oficiales de la ruta
  List<_Parada> _paradas = const [
    _Parada(
      id: 'parada_a_villadela',
      nombre: 'Cruce Villadela',
      etiqueta: 'A',
      punto: RutaContinental.paradaAVilladela,
      radio: 20,
      color: _kParadaA,
    ),
    _Parada(
      id: 'parada_b_teleferico',
      nombre: 'Teleférico Amarillo - Mirador',
      etiqueta: 'B',
      punto: RutaContinental.paradaBTeleferico,
      radio: 20,
      color: _kParadaB,
    ),
  ];
  final Map<String, _Geocerca> _estados = {
    'parada_a_villadela': _Geocerca(),
    'parada_b_teleferico': _Geocerca(),
  };

  // GPS físico real del dispositivo
  final List<LatLng> _rastroUsuario = [];
  Position? _posUsuario;
  LatLng? _posFiltrada;
  double _velocidadRealKmh = 0.0;
  double _distanciaRealM = 0.0;
  bool _marcandoAsistencia = false;
  // Contador anti-rebote bajo techo: exige 2 lecturas seguidas con precisión <= 14 m dentro de Parada A
  int _lecturasConsecutivasEnA = 0;

  // Map Matching y Alerta de desvío de ruta (> 20 m de RutaContinental.circuitoCompleto)
  bool _fueraDeRuta = false;
  double? _distanciaRutaM;
  int _lecturasFueraRuta = 0;

  // Conductores reales de SQLite
  List<_VehiculoFlota> _vehiculos = [];
  _VehiculoFlota? _vehiculoSeleccionado;

  // Controlador de cámara animada a 60 fps (estilo Google Maps / Uber)
  AnimationController? _animCamara;
  LatLng? _camDesde;
  LatLng? _camHasta;
  double _camZoomDesde = 18.0;
  double _camZoomHasta = 18.0;
  double _camRotDesde = 0.0;
  double _camRotHasta = 0.0;

  // Curvas suavizadas (Catmull-Rom) y flechas direccionales precalculadas de la ruta oficial
  late final List<LatLng> _rutaIdaSuave =
      FiltroGpsKalman.suavizarCurvaCatmullRom(RutaContinental.puntosIda);
  late final List<LatLng> _rutaVueltaSuave =
      FiltroGpsKalman.suavizarCurvaCatmullRom(RutaContinental.puntosVuelta);
  late final List<({LatLng punto, double rumboGrados})> _flechasIda =
      FiltroGpsKalman.generarFlechasRuta(RutaContinental.puntosIda);
  late final List<({LatLng punto, double rumboGrados})> _flechasVuelta =
      FiltroGpsKalman.generarFlechasRuta(RutaContinental.puntosVuelta);

  bool _seguir = true;
  bool _modoNavegacion = false;
  bool _primerCentradoLocal = false;
  DateTime? _ultimoEventoGpsLocal;
  bool _mapaListo = false;
  String? _errorGps;
  _Estilo _estilo = _Estilo.hibrido;
  final int _vueltasUsuario = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pulso = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat();

    _asegurarAnimMarcador();
    if (_modoFlotaEnLinea) {
      _seguir = false;
      _asegurarAnimFlota();
    }

    SupabaseSyncService.instance.cambiosRemotosNotifier.addListener(
      _onDatosActualizadosEnVivo,
    );
    UbicacionVivoService.instance.vueltasActualizadasNotifier.addListener(
      _onDatosActualizadosEnVivo,
    );

    _cargarParadas();
    _cargarFlotaConductores().then((_) {
      if (!mounted) return;
      if (_modoFlotaEnLinea) {
        _iniciarMonitoreoFlotaEnLinea();
      } else if (_esSeguimientoRemoto) {
        _iniciarSeguimientoRemoto();
      } else {
        unawaited(ActividadMovimientoService.instance.iniciar());
        _iniciarGps();
        _iniciarBrujula();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (!_modoFlotaEnLinea) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _appEnSegundoPlano = true;
      _timerFlotaEnLinea?.cancel();
      _animFlota?.stop();
    } else if (state == AppLifecycleState.resumed) {
      if (_appEnSegundoPlano) {
        _appEnSegundoPlano = false;
        _iniciarMonitoreoFlotaEnLinea();
      }
    }
  }

  /// Controlador único compartido para interpolar suavemente a todos los vehículos en línea (0 lag).
  AnimationController _asegurarAnimFlota() {
    if (_animFlota != null) return _animFlota!;
    final ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..addListener(() {
        if (_posesFlota.isEmpty) return;
        final t = _animFlota?.value ?? 1.0;
        final mapa = <String, _PoseFlotaVisual>{};
        _posesFlota.forEach((id, pose) {
          mapa[id] = _PoseFlotaVisual(
            idConductor: id,
            posicion: pose.posicionEn(t),
            rumboGrados: pose.rumboEn(t),
            velocidadKmh: pose.ubicacion.velocidadKmh,
            ubicacion: pose.ubicacion,
          );
        });
        _flotaAnimadaNotifier.value = mapa;

        // Si el directivo enfocó a un conductor en línea, sincronizar su posición animada
        final selId = _vehiculoSeleccionado?.idConductor;
        if (selId != null && mapa.containsKey(selId)) {
          final poseSel = mapa[selId]!;
          _posAnimadaNotifier.value = poseSel.posicion;
          _rumboNotifier.value = poseSel.rumboGrados;
        }
      });
    _animFlota = ctrl;
    return ctrl;
  }

  void _iniciarMonitoreoFlotaEnLinea() {
    _timerFlotaEnLinea?.cancel();
    _consultarFlotaEnLinea();
    _timerFlotaEnLinea = Timer.periodic(
      const Duration(milliseconds: 2500),
      (_) {
        if (!_appEnSegundoPlano) _consultarFlotaEnLinea();
      },
    );
  }

  Future<void> _consultarFlotaEnLinea() async {
    if (!mounted || _consultandoFlota || _appEnSegundoPlano) return;
    _consultandoFlota = true;
    try {
      final activos = await UbicacionVivoService.instance
          .obtenerConductoresEnLinea(soloEnLinea: true);
      if (!mounted) return;

      final idsActivos = activos.map((u) => u.idConductor).toSet();
      // Eliminar inmediatamente los conductores que se desconectaron (> 90 s sin señal)
      _posesFlota.removeWhere((id, _) => !idsActivos.contains(id));

      final tPrev = _animFlota?.value ?? 1.0;
      for (final rem in activos) {
        final destino = LatLng(rem.lat, rem.lon);
        final existente = _posesFlota[rem.idConductor];
        if (existente == null) {
          _posesFlota[rem.idConductor] = _PoseFlotaAnimada(
            desde: destino,
            hasta: destino,
            rumboDesde: rem.rumbo,
            rumboHasta: rem.rumbo,
            ubicacion: rem,
          );
        } else {
          final posActual = existente.posicionEn(tPrev);
          final rumboActual = existente.rumboEn(tPrev);
          final dist = FiltroGpsKalman.distanciaMetros(posActual, destino);
          double nuevoRumbo = rem.rumbo;
          if (dist >= 3.0) {
            nuevoRumbo =
                FiltroGpsKalman.calcularRumboGrados(posActual, destino);
          } else if (nuevoRumbo == 0.0) {
            nuevoRumbo = rumboActual;
          }
          final deltaRumbo = ((nuevoRumbo - rumboActual + 540) % 360) - 180;

          existente
            ..desde = dist > 500.0 ? destino : posActual
            ..hasta = destino
            ..rumboDesde = rumboActual
            ..rumboHasta = rumboActual + deltaRumbo
            ..ubicacion = rem;
        }
      }

      // Actualizar estado visual inmediato (si hay 0 activos, limpiar mapa)
      if (_posesFlota.isEmpty) {
        _animFlota?.stop();
        _flotaAnimadaNotifier.value = const {};
      } else {
        final snapshot = <String, _PoseFlotaVisual>{};
        _posesFlota.forEach((id, pose) {
          snapshot[id] = _PoseFlotaVisual(
            idConductor: id,
            posicion: pose.desde,
            rumboGrados: pose.rumboDesde % 360,
            velocidadKmh: pose.ubicacion.velocidadKmh,
            ubicacion: pose.ubicacion,
          );
        });
        _flotaAnimadaNotifier.value = snapshot;
        _asegurarAnimFlota().forward(from: 0.0);
      }

      // Si el directivo estaba enfocando un conductor en línea, refrescar su telemetría
      final selId = _vehiculoSeleccionado?.idConductor;
      UbicacionRemota? remSel;
      if (selId != null) {
        for (final u in activos) {
          if (u.idConductor == selId) {
            remSel = u;
            break;
          }
        }
      }

      setState(() {
        _enLineaActual = activos;
        if (selId != null) {
          _ubicacionRemota = remSel;
          if (remSel != null) {
            final pt = LatLng(remSel.lat, remSel.lon);
            _posFiltrada = pt;
            _velocidadRealKmh = remSel.velocidadKmh;
            _rumboGrados = remSel.rumbo;
            _rumboValido = true;
            if (remSel.vueltasHoy != null) {
              _vueltasRemotasHoy = remSel.vueltasHoy;
            }
            for (final pa in _paradas) {
              final poligono = pa.etiqueta == 'A'
                  ? RutaContinental.rectanguloParadaA
                  : RutaContinental.rectanguloParadaB;
              final d =
                  RutaContinental.distanciaAlRectanguloMetros(pt, poligono);
              _estados.putIfAbsent(pa.id, () => _Geocerca());
              _estados[pa.id]!.actualizar(
                distancia: d,
                accuracy: remSel.precisionM,
                radio: pa.radio,
              );
              _estados[pa.id]!.dentro = pa.etiqueta == 'A'
                  ? RutaContinental.estaEnZonaParadaA(pt, poligono)
                  : RutaContinental.estaEnZonaParadaB(pt, poligono);
            }
          }
        }
      });

      // Seguimiento suave del conductor enfocado O encuadre inicial de toda la flota en línea
      if (selId != null && remSel != null && _seguir && _mapaListo) {
        _animarCamaraHacia(
          LatLng(remSel.lat, remSel.lon),
          zoom: math.max(_map.camera.zoom, 17.8),
        );
      } else if (!_primerEncuadreFlota && _mapaListo) {
        _primerEncuadreFlota = true;
        _encuadrarFlotaEnLinea();
      }
    } catch (_) {
    } finally {
      _consultandoFlota = false;
    }
  }

  void _encuadrarFlotaEnLinea() {
    if (!_mapaListo) return;
    final puntos = _enLineaActual.map((u) => LatLng(u.lat, u.lon)).toList();
    if (puntos.isEmpty) {
      _verRutaCompleta();
      return;
    }
    if (puntos.length == 1) {
      _animarCamaraHacia(puntos.first, zoom: 16.8);
      return;
    }
    setState(() {
      _seguir = false;
      _modoNavegacion = false;
    });
    _map.fitCamera(
      CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(puntos),
        padding: const EdgeInsets.fromLTRB(52, 140, 52, 230),
      ),
    );
  }

  void _seleccionarConductorFlota(String idConductor) {
    _VehiculoFlota? veh;
    for (final v in _vehiculos) {
      if (v.idConductor == idConductor) {
        veh = v;
        break;
      }
    }
    UbicacionRemota? rem;
    for (final u in _enLineaActual) {
      if (u.idConductor == idConductor) {
        rem = u;
        break;
      }
    }
    if (veh == null) return;

    final pt = rem != null ? LatLng(rem.lat, rem.lon) : null;
    setState(() {
      _vehiculoSeleccionado = veh;
      _ubicacionRemota = rem;
      _posFiltrada = pt;
      _velocidadRealKmh = rem?.velocidadKmh ?? 0.0;
      _rumboGrados = rem?.rumbo ?? 0.0;
      _rumboValido = rem != null;
      _vueltasRemotasHoy = rem?.vueltasHoy;
      _distanciaRealM = 0.0;
      _rastroUsuario.clear();
      _seguir = true;
      if (pt != null && rem != null) {
        _posAnimadaNotifier.value = pt;
        _rumboNotifier.value = rem.rumbo;
        for (final pa in _paradas) {
          final poligono = pa.etiqueta == 'A'
              ? RutaContinental.rectanguloParadaA
              : RutaContinental.rectanguloParadaB;
          final d = RutaContinental.distanciaAlRectanguloMetros(pt, poligono);
          _estados.putIfAbsent(pa.id, () => _Geocerca());
          _estados[pa.id]!.actualizar(
            distancia: d,
            accuracy: rem.precisionM,
            radio: pa.radio,
          );
          _estados[pa.id]!.dentro = pa.etiqueta == 'A'
              ? RutaContinental.estaEnZonaParadaA(pt, poligono)
              : RutaContinental.estaEnZonaParadaB(pt, poligono);
        }
      }
    });

    if (pt != null && _mapaListo) {
      _animarCamaraHacia(pt, zoom: 17.8);
    }
  }

  void _volverAVistaFlotaTodos() {
    setState(() {
      _vehiculoSeleccionado = null;
      _ubicacionRemota = null;
      _posFiltrada = null;
      _posAnimadaNotifier.value = null;
      _fueraDeRuta = false;
      _seguir = false;
      _modoNavegacion = false;
    });
    _encuadrarFlotaEnLinea();
  }

  /// Inicializa de forma segura el controlador de animación de 60 fps (compatible con Hot Reload).
  AnimationController _asegurarAnimMarcador() {
    if (_animMarcador != null) return _animMarcador!;
    final ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 450),
    )..addListener(() {
        final desde = _animDesde;
        final hasta = _animHasta;
        if (desde == null || hasta == null) return;
        final t = Curves.easeOutCubic.transform(_animMarcador?.value ?? 1.0);
        _posAnimadaNotifier.value = LatLng(
          desde.latitude + (hasta.latitude - desde.latitude) * t,
          desde.longitude + (hasta.longitude - desde.longitude) * t,
        );
      });
    _animMarcador = ctrl;
    return ctrl;
  }

  void _onDatosActualizadosEnVivo() {
    if (!mounted) return;
    _cargarFlotaConductores();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SupabaseSyncService.instance.cambiosRemotosNotifier.removeListener(
      _onDatosActualizadosEnVivo,
    );
    UbicacionVivoService.instance.vueltasActualizadasNotifier.removeListener(
      _onDatosActualizadosEnVivo,
    );
    _timerFlotaEnLinea?.cancel();
    _timerSeguimientoRemoto?.cancel();
    _timerRefrescoGps?.cancel();
    _subGps?.cancel();
    _subBrujula?.cancel();
    _rumboNotifier.dispose();
    _posAnimadaNotifier.dispose();
    _flotaAnimadaNotifier.dispose();
    _animFlota?.dispose();
    _animCamara?.dispose();
    _animMarcador?.dispose();
    _pulso.dispose();
    super.dispose();
  }

  /// Anima suavemente el marcador azul desde la posición actual hasta [destino] a 60 fps.
  void _animarMarcadorHacia(LatLng destino) {
    final actual = _posAnimadaNotifier.value;
    if (actual == null) {
      _animDesde = destino;
      _animHasta = destino;
      _posAnimadaNotifier.value = destino;
      return;
    }
    final dist = FiltroGpsKalman.distanciaMetros(actual, destino);
    if (dist < 0.25) return;
    if (dist > 120.0) {
      // Si es una reubicación grande (>120 m), posicionar directo sin arrastrar toda la ciudad
      _animDesde = destino;
      _animHasta = destino;
      _posAnimadaNotifier.value = destino;
      return;
    }
    _animDesde = actual;
    _animHasta = destino;
    _asegurarAnimMarcador().forward(from: 0.0);
  }

  /// Desliza la cámara del mapa a 60 fps (centro, zoom y rotación) estilo Google Maps.
  void _animarCamaraHacia(
    LatLng destino, {
    double? zoom,
    double? rotacion,
    Duration duracion = const Duration(milliseconds: 520),
  }) {
    if (!_mapaListo || !mounted) return;
    final cam = _map.camera;
    final targetZoom = zoom ?? cam.zoom;
    final targetRot = rotacion ?? (_modoNavegacion ? -_rumboGrados : cam.rotation);

    // Si el cambio es mínimo, aplicar directo sin reiniciar animación
    final dist = FiltroGpsKalman.distanciaMetros(cam.center, destino);
    final dZoom = (targetZoom - cam.zoom).abs();
    final dRot = (((targetRot - cam.rotation + 540) % 360) - 180).abs();
    if (dist < 0.6 && dZoom < 0.02 && dRot < 1.0) return;

    _camDesde = cam.center;
    _camHasta = destino;
    _camZoomDesde = cam.zoom;
    _camZoomHasta = targetZoom;
    _camRotDesde = cam.rotation;
    // Camino más corto para rotación (evita giros de 350° al cruzar Norte)
    final deltaRot = ((targetRot - cam.rotation + 540) % 360) - 180;
    _camRotHasta = cam.rotation + deltaRot;

    _animCamara ??= AnimationController(
      vsync: this,
      duration: duracion,
    )..addListener(() {
        if (!_mapaListo || _camDesde == null || _camHasta == null) return;
        final t = Curves.easeOutCubic.transform(_animCamara!.value);
        final lat =
            _camDesde!.latitude + (_camHasta!.latitude - _camDesde!.latitude) * t;
        final lon = _camDesde!.longitude +
            (_camHasta!.longitude - _camDesde!.longitude) * t;
        final z = _camZoomDesde + (_camZoomHasta - _camZoomDesde) * t;
        final r = _camRotDesde + (_camRotHasta - _camRotDesde) * t;
        _map.moveAndRotate(LatLng(lat, lon), z, r);
      });

    _animCamara!.duration = duracion;
    _animCamara!.forward(from: 0.0);
  }

  void _alternarModoNavegacion() {
    setState(() {
      _modoNavegacion = !_modoNavegacion;
      if (_modoNavegacion) _seguir = true;
    });
    if (_posFiltrada != null && _mapaListo) {
      _animarCamaraHacia(
        _posFiltrada!,
        zoom: _modoNavegacion ? math.max(_map.camera.zoom, 18.6) : 18.0,
        rotacion: _modoNavegacion ? -_rumboGrados : 0.0,
        duracion: const Duration(milliseconds: 600),
      );
    } else if (_mapaListo && !_modoNavegacion) {
      _animarCamaraHacia(
        _map.camera.center,
        rotacion: 0.0,
        duracion: const Duration(milliseconds: 450),
      );
    }
  }

  void _cambiarEstiloMapa() {
    setState(() {
      switch (_estilo) {
        case _Estilo.hibrido:
          _estilo = _Estilo.calles;
          break;
        case _Estilo.calles:
          _estilo = _Estilo.oscuro;
          break;
        case _Estilo.oscuro:
          _estilo = _Estilo.hibrido;
          break;
      }
    });
  }

  String get _nombreEstiloMapa {
    switch (_estilo) {
      case _Estilo.hibrido:
        return 'Satélite + Calles';
      case _Estilo.calles:
        return 'Mapa Calles';
      case _Estilo.oscuro:
        return 'Modo Nocturno';
    }
  }

  /// Modo Seguimiento Remoto: consulta cada 2.5 segundos en Supabase la ubicación real
  /// que está transmitiendo el celular del conductor monitoreado.
  void _iniciarSeguimientoRemoto() {
    _timerSeguimientoRemoto?.cancel();
    _subGps?.cancel();
    _timerRefrescoGps?.cancel();
    _kalman.reiniciar();
    if (mounted) {
      setState(() {
        _seguir = true;
        _primerCentradoRemoto = false;
        _rastroUsuario.clear();
        _posFiltrada = null;
        _posAnimadaNotifier.value = null;
        _ubicacionRemota = null;
        _vueltasRemotasHoy = null;
        _ticksRemotos = 0;
        _fueraDeRuta = false;
        _distanciaRutaM = null;
        _lecturasFueraRuta = 0;
      });
    }
    _consultarUbicacionRemota();
    _timerSeguimientoRemoto = Timer.periodic(
      const Duration(milliseconds: 1500),
      (_) => _consultarUbicacionRemota(),
    );
  }

  Future<void> _consultarUbicacionRemota() async {
    final idObj = _idConductorObjetivo;
    if (idObj == null || idObj.isEmpty || !mounted) return;

    final rem =
        await UbicacionVivoService.instance.obtenerUbicacionConductor(idObj);
    if (!mounted) return;

    // Consultar vueltas del día en Supabase periódicamente (y en el primer ciclo) para que
    // Supervisor / Superadmin / Inspector / Admin vean "Vueltas hoy" siempre actualizado en vivo.
    _ticksRemotos++;
    if (_ticksRemotos == 1 || _ticksRemotos % 6 == 0) {
      UbicacionVivoService.instance.obtenerVueltasHoyRemoto(idObj).then((cnt) {
        if (cnt != null && mounted) {
          setState(() => _vueltasRemotasHoy = cnt);
        }
      });
    }

    if (rem == null) {
      if (_ubicacionRemota != null) {
        setState(() => _ubicacionRemota = null);
      }
      return;
    }
    if (rem.vueltasHoy != null) {
      _vueltasRemotasHoy = math.max(_vueltasRemotasHoy ?? 0, rem.vueltasHoy!);
    }

    final cruda = LatLng(rem.lat, rem.lon);
    final previa = _posFiltrada;
    final enParada = RutaContinental.estaEnZonaParadaA(cruda) ||
        RutaContinental.estaEnZonaParadaB(cruda);

    // 1. Filtro Kalman cinemático + Anti-teletransporte
    LatLng filtrada = _kalman.procesar(
      cruda,
      accuracyM: rem.precisionM,
      velocidadMs: rem.velocidadKmh / 3.6,
      tiempo: rem.actualizadoEn,
      rumboGrados: rem.rumbo > 0 ? rem.rumbo : null,
      forzarEnParada: enParada,
    );
    if (_kalman.ultimoFueRechazado) {
      return;
    }
    final fueReubicacion = _kalman.ultimoFueReubicacion;

    // 2. Map Matching simplificado sobre la polilínea oficial:
    // solo pega sobre la calle cuando circula en vehículo (>= 10 km/h), nunca quieto o en casa.
    final circulandoEnVehiculo = rem.velocidadKmh >= 10.0;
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
    final fueraAhora = !enParada &&
        mapMatch.fueraDeRuta &&
        rem.precisionM <= 22.0 &&
        (circulandoEnVehiculo || mapMatch.distanciaRutaMetros >= 35.0);
    if (fueraAhora) {
      _lecturasFueraRuta++;
    } else {
      _lecturasFueraRuta = 0;
    }

    final despM = (previa == null || fueReubicacion)
        ? 0.0
        : FiltroGpsKalman.distanciaMetros(previa, filtrada);

    // 3. Deslizar marcador suavemente a 60 fps hacia la nueva coordenada
    _animarMarcadorHacia(filtrada);

    setState(() {
      _ubicacionRemota = rem;
      _posFiltrada = filtrada;
      _distanciaRutaM = mapMatch.distanciaRutaMetros;
      _fueraDeRuta = _lecturasFueraRuta >= 2;
      _velocidadRealKmh = (rem.velocidadKmh >= 2.5 && despM >= 1.5)
          ? rem.velocidadKmh
          : 0.0;
      _errorGps = null;

      if (despM >= 2.5 && previa != null && !fueReubicacion) {
        final nuevoRumbo =
            FiltroGpsKalman.calcularRumboGrados(previa, filtrada);
        final delta = ((nuevoRumbo - _rumboGrados + 540) % 360) - 180;
        _rumboGrados = (_rumboGrados + delta * 0.45 + 360) % 360;
        _rumboNotifier.value = _rumboGrados;
        _rumboValido = true;
      } else if (rem.rumbo > 0 && despM >= 2.0) {
        _rumboGrados = rem.rumbo;
        _rumboNotifier.value = rem.rumbo;
        _rumboValido = true;
      }

      const umbralAvance = 3.5;
      const maxSaltoValidoM = 35.0;
      if (!fueReubicacion &&
          previa != null &&
          rem.precisionM <= 35 &&
          despM >= umbralAvance &&
          despM <= maxSaltoValidoM) {
        _distanciaRealM += despM;
      }

      if (fueReubicacion || _rastroUsuario.isEmpty) {
        _rastroUsuario
          ..clear()
          ..add(filtrada);
      } else if (despM >= umbralAvance && despM <= maxSaltoValidoM) {
        final dUlt =
            FiltroGpsKalman.distanciaMetros(_rastroUsuario.last, filtrada);
        if (dUlt >= umbralAvance && dUlt <= maxSaltoValidoM) {
          _rastroUsuario.add(filtrada);
          if (_rastroUsuario.length > 500) _rastroUsuario.removeAt(0);
        }
      }

      // Actualizar estado respecto a Parada A y Parada B con la posición filtrada del celular del conductor
      for (final pa in _paradas) {
        final poligono = pa.etiqueta == 'A'
            ? RutaContinental.rectanguloParadaA
            : RutaContinental.rectanguloParadaB;
        final d =
            RutaContinental.distanciaAlRectanguloMetros(filtrada, poligono);
        _estados.putIfAbsent(pa.id, () => _Geocerca());
        _estados[pa.id]!.actualizar(
          distancia: d,
          accuracy: rem.precisionM,
          radio: pa.radio,
        );
        _estados[pa.id]!.dentro = pa.etiqueta == 'A'
            ? RutaContinental.estaEnZonaParadaA(filtrada, poligono)
            : RutaContinental.estaEnZonaParadaB(filtrada, poligono);
      }
    });

    if (_mapaListo && (_seguir || !_primerCentradoRemoto)) {
      _primerCentradoRemoto = true;
      _animarCamaraHacia(
        filtrada,
        zoom: math.max(_map.camera.zoom, 18.2),
      );
    }
  }

  // ---------- Carga 100% Real desde SQLite ----------
  Future<void> _cargarFlotaConductores() async {
    try {
      final hoy = DateTime.now().toIso8601String().substring(0, 10);
      final conductoresBd = await DatabaseHelper.instance.conductoresConAuto();
      final asistenciasBd =
          await DatabaseHelper.instance.asistenciasDetalle(fecha: hoy);
      final vueltasHoyBd =
          await DatabaseHelper.instance.vueltasDetalle(fecha: hoy);
      final sancionesBd =
          await DatabaseHelper.instance.sancionesDetalle(fecha: hoy);

      final asistenciasPorConductor = <String, Map<String, dynamic>>{};
      for (final a in asistenciasBd) {
        final idC = a['id_conductor']?.toString() ?? '';
        if (idC.isNotEmpty) {
          asistenciasPorConductor[idC] = a;
        }
      }

      final vueltasPorConductor = <String, int>{};
      for (final v in vueltasHoyBd) {
        final idC = v['id_conductor']?.toString() ?? '';
        if (idC.isNotEmpty) {
          vueltasPorConductor[idC] = (vueltasPorConductor[idC] ?? 0) + 1;
        }
      }

      final sancionActivaPorConductor = <String, Map<String, dynamic>>{};
      for (final s in sancionesBd) {
        final idC = s['id_conductor']?.toString() ?? '';
        if (idC.isEmpty) continue;
        final est = s['estado']?.toString() ?? '';
        final cerradaHoy = est == 'cumplida' &&
            (s['updated_at']?.toString() ?? '').startsWith(hoy);
        if (est == 'pendiente' || cerradaHoy) {
          sancionActivaPorConductor.putIfAbsent(idC, () => s);
        }
      }

      final List<_VehiculoFlota> flota = [];

      for (int i = 0; i < conductoresBd.length; i++) {
        final c = conductoresBd[i];
        final id = c['id_conductor']?.toString() ?? '';
        final nombre = c['nombre']?.toString() ?? 'Conductor #${i + 1}';
        final unidad = c['numero_interno']?.toString() ?? '${i + 1}';
        final placa = c['placa']?.toString() ?? 'S/P';
        final foto = c['foto']?.toString() ?? '';
        final asist = asistenciasPorConductor[id];
        final sancion = sancionActivaPorConductor[id];

        String estado;
        String hora;
        LatLng? posReg;

        if (asist != null) {
          final st = asist['estado']?.toString().toLowerCase() ?? 'presente';
          if (st == 'tardanza') {
            estado = 'tardanza';
          } else if (st == 'falta') {
            estado = 'falta';
          } else {
            estado = 'tiempo';
          }
          hora = asist['hora_llegada']?.toString() ?? '--:--';
          final lat = (asist['latitud'] as num?)?.toDouble();
          final lon = (asist['longitud'] as num?)?.toDouble();
          if (lat != null && lon != null) {
            posReg = LatLng(lat, lon);
          }
        } else {
          estado = 'falta';
          hora = 'Sin marcar';
        }

        final vueltasHoy = vueltasPorConductor[id] ?? 0;
        final hechasCastigo =
            (sancion?['vueltas_cumplidas'] as num?)?.toInt() ?? 0;
        final metaCastigo =
            (sancion?['vueltas_asignadas'] as num?)?.toInt() ?? 0;

        flota.add(
          _VehiculoFlota(
            idConductor: id,
            nombre: nombre,
            unidad: unidad,
            placa: placa,
            foto: foto,
            estadoAsistencia: estado,
            horaMarcacion: hora,
            posicionRegistrada: posReg,
            vueltasHoy: vueltasHoy,
            vueltasCastigoCumplidas: hechasCastigo,
            metaVueltasCastigo: metaCastigo,
          ),
        );
      }

      if (!mounted) return;
      setState(() {
        final miIdConductor = SesionService.instance.idConductor;
        if (SesionService.instance.esConductor &&
            miIdConductor != null &&
            miIdConductor.isNotEmpty) {
          _vehiculos =
              flota.where((v) => v.idConductor == miIdConductor).toList();
          if (_vehiculos.isEmpty && flota.isNotEmpty) {
            _vehiculos = [flota.first];
          }
        } else {
          _vehiculos = flota;
        }

        final idSelPrevio = _vehiculoSeleccionado?.idConductor;
        if (idSelPrevio != null && _vehiculos.isNotEmpty) {
          _vehiculoSeleccionado = _vehiculos.firstWhere(
            (v) => v.idConductor == idSelPrevio,
            orElse: () => _vehiculos.first,
          );
        } else if (widget.conductorMonitoreado != null &&
            _vehiculos.isNotEmpty) {
          final idBuscado =
              widget.conductorMonitoreado!['id_conductor']?.toString();
          final unidadBuscada =
              widget.conductorMonitoreado!['unidad']?.toString();
          _vehiculoSeleccionado = _vehiculos.firstWhere(
            (v) =>
                (idBuscado != null && v.idConductor == idBuscado) ||
                (unidadBuscada != null && v.unidad == unidadBuscada),
            orElse: () => _vehiculos.first,
          );
        } else if (miIdConductor != null && _vehiculos.isNotEmpty) {
          _vehiculoSeleccionado = _vehiculos.firstWhere(
            (v) => v.idConductor == miIdConductor,
            orElse: () => _vehiculos.first,
          );
        } else if (!_modoFlotaEnLinea && _vehiculos.isNotEmpty) {
          _vehiculoSeleccionado = _vehiculos.first;
        }
      });

      if (_posUsuario != null) {
        _alRecibirPosicion(_posUsuario!);
      }
    } catch (e) {
      debugPrint('Error cargando flota GPS: $e');
    }
  }

  // ---------- Brújula y Sensores ----------
  void _iniciarBrujula() {
    try {
      final stream = FlutterCompass.events;
      if (stream == null) {
        _brujulaDisponible = false;
        return;
      }
      _subBrujula = stream.listen(
        (event) {
          final heading = event.heading;
          if (heading == null || heading.isNaN) return;
          _brujulaDisponible = true;
          _aplicarRumbo(heading);
        },
        onError: (_) => _brujulaDisponible = false,
        cancelOnError: false,
      );
    } catch (_) {
      _brujulaDisponible = false;
    }
  }

  void _aplicarRumbo(double nuevo) {
    if (!mounted) return;
    final delta = ((nuevo - _rumboGrados + 540) % 360) - 180;
    _rumboGrados = (_rumboGrados + delta * 0.25 + 360) % 360;
    _rumboNotifier.value = _rumboGrados;
    if (_modoNavegacion &&
        _seguir &&
        _mapaListo &&
        (_animCamara == null || !_animCamara!.isAnimating)) {
      _map.rotate(-_rumboGrados);
    }
    if (!_rumboValido) {
      setState(() => _rumboValido = true);
    }
  }

  // ---------- Datos de Paradas A y B ----------
  Future<void> _cargarParadas() async {
    final db = await DatabaseHelper.instance.database;
    final filas = await db.query('punto_de_control');
    if (filas.isEmpty) return;

    final lista = <_Parada>[];

    String? idA;
    for (final f in filas) {
      final esAsistencia = (f['es_punto_asistencia'] as num?)?.toInt() == 1;
      final nombre = f['nombre']?.toString().toLowerCase() ?? '';
      if (esAsistencia || nombre.contains('villadela')) {
        idA = f['id_punto']?.toString();
        break;
      }
    }
    idA ??= filas.isNotEmpty ? filas.first['id_punto']?.toString() : null;

    for (final f in filas) {
      final nombre = f['nombre']?.toString() ?? 'Parada';
      final id = f['id_punto']?.toString() ?? nombre;
      final esA = id == idA;
      final puntoOficial = esA
          ? RutaContinental.paradaAVilladela
          : RutaContinental.paradaBTeleferico;
      lista.add(
        _Parada(
          id: id,
          nombre: nombre,
          etiqueta: esA ? 'A' : 'B',
          punto: puntoOficial,
          radio: (f['radio_m'] as num?)?.toDouble() ?? 20,
          color: esA ? _kParadaA : _kParadaB,
        ),
      );
    }
    lista.sort((a, b) => a.etiqueta.compareTo(b.etiqueta));

    if (!mounted) return;
    setState(() {
      _paradas = lista;
      for (final p in lista) {
        _estados.putIfAbsent(p.id, () => _Geocerca());
      }
    });

    if (_posUsuario != null) {
      _alRecibirPosicion(_posUsuario!);
    }
  }

  // ---------- GPS Físico Real del Dispositivo ----------
  Future<void> _iniciarGps() async {
    final err = await GpsService.instance.asegurarPermisos();
    if (err != null) {
      if (mounted) setState(() => _errorGps = err);
      return;
    }

    // 1. Usar de inmediato la última lectura fresca del stream compartido (<10 s) si existe;
    // solo aceptar caché del sistema si es muy reciente (<15 s) y precisa (<=25 m) para no
    // trazar líneas falsas desde ubicaciones viejas.
    final fresca = GpsService.instance.obtenerUltimaPosicionFresca(
      maxEdad: const Duration(seconds: 10),
    );
    if (fresca != null && mounted) {
      _alRecibirPosicion(fresca, permitirMarcarAsistencia: true);
    } else {
      final ultima = await GpsService.instance.obtenerUltimaPosicionConocida();
      if (ultima != null && mounted) {
        final edadSeg = DateTime.now().difference(ultima.timestamp).inSeconds.abs();
        if (edadSeg <= 15 && ultima.accuracy <= 25.0) {
          _alRecibirPosicion(ultima, permitirMarcarAsistencia: false);
        }
      }
    }

    // 2. Suscribirse al stream continuo compartido del GPS (sin conflicto con UbicacionVivoService)
    _subGps?.cancel();
    _subGps = GpsService.instance
        .obtenerStreamPosicion(distanceFilterM: 0, usarForeground: false)
        .listen(
      (pos) => _alRecibirPosicion(pos, permitirMarcarAsistencia: true),
      onError: (e) {
        if (mounted) setState(() => _errorGps = 'Error de GPS: $e');
      },
    );

    // 3. Solicitar lectura inicial fresca solo si aún no tenemos posición del stream
    if (_posUsuario == null) {
      GpsService.instance
          .obtenerPosicionActual(timeout: const Duration(seconds: 6))
          .then((pos) {
        if (pos != null && mounted && _posUsuario == null) {
          _alRecibirPosicion(pos, permitirMarcarAsistencia: true);
        }
      }).catchError((_) {});
    }

    // 4. Watchdog suave: solo consulta getCurrentPosition si el stream lleva >8 s sin emitir
    // (evita pelear con el stream y evita forzar lecturas erráticas de Wi-Fi/antena cada 3 s)
    _timerRefrescoGps?.cancel();
    _timerRefrescoGps = Timer.periodic(const Duration(seconds: 4), (_) async {
      if (!mounted) return;
      final ult = _ultimoEventoGpsLocal;
      if (ult != null && DateTime.now().difference(ult).inSeconds < 8) {
        return;
      }
      try {
        final pos = await GpsService.instance.obtenerPosicionActual(
          timeout: const Duration(seconds: 4),
        );
        if (pos != null && mounted) {
          _alRecibirPosicion(pos, permitirMarcarAsistencia: true);
        }
      } catch (_) {}
    });
  }

  void _alRecibirPosicion(Position p, {bool permitirMarcarAsistencia = true}) {
    if (!mounted) return;

    _ultimoEventoGpsLocal = DateTime.now();
    final cruda = LatLng(p.latitude, p.longitude);
    final previa = _posFiltrada;
    final senalLimpia = p.accuracy > 0 && p.accuracy <= 18.0;
    // Solo forzar respuesta rápida en parada cuando la señal GPS es buena (<= 18 m)
    final enParada = senalLimpia &&
        (RutaContinental.estaEnZonaParadaA(cruda) ||
            RutaContinental.estaEnZonaParadaB(cruda));
    // Motor Kalman cinemático + Activity Recognition + Anti-teletransporte + Map Matching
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

    // Si el filtro detectó un salto imposible (Wi-Fi/antena) o mala señal, ignorarlo por completo
    if (_kalman.ultimoFueRechazado) {
      return;
    }
    final fueReubicacion = _kalman.ultimoFueReubicacion;

    // Map Matching simplificado sobre la polilínea oficial:
    // solo pega sobre la calle cuando el vehículo circula (>= 10 km/h), nunca quieto ni caminando en casa.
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
    final fueraAhora = !enParada &&
        mapMatch.fueraDeRuta &&
        p.accuracy <= 22.0 &&
        (circulandoEnVehiculo || mapMatch.distanciaRutaMetros >= 35.0);
    if (fueraAhora) {
      _lecturasFueraRuta++;
    } else {
      _lecturasFueraRuta = 0;
    }
    _animarMarcadorHacia(filtrada);
    final desplazamientoFiltradoM = (previa == null || fueReubicacion)
        ? 0.0
        : ReglasAsistencia.calcularDistanciaMetros(
            lat1: previa.latitude,
            lon1: previa.longitude,
            lat2: filtrada.latitude,
            lon2: filtrada.longitude,
          );
    _Parada? paradaDetectadaParaAsistencia;

    setState(() {
      _posUsuario = p;
      _posFiltrada = filtrada;
      _distanciaRutaM = mapMatch.distanciaRutaMetros;
      _fueraDeRuta = _lecturasFueraRuta >= 2;
      _errorGps = null;
      // Si el usuario está quieto (sin desplazamiento real o velocidad < 0.7 m/s ≈ 2.5 km/h), mostrar 0.0 km/h
      _velocidadRealKmh = (p.speed >= 0.7 && desplazamientoFiltradoM >= 1.2)
          ? (p.speed * 3.6)
          : 0.0;

      // Solo sumar recorrido cuando hay desplazamiento real por encima del error GPS actual
      // (evita sumar metros falsos a 0.0 km/h bajo techo con ±18-20 m).
      final double umbralMovimientoReal = p.accuracy <= 10.0
          ? 3.0
          : (p.accuracy * 0.55).clamp(4.5, 12.0);
      const maxSaltoValidoM = 35.0;
      final bool lecturaValidaParaRecorrido =
          p.accuracy <= 25.0 && (p.speed >= 0.6 || p.accuracy <= 14.0);
      if (!fueReubicacion &&
          previa != null &&
          lecturaValidaParaRecorrido &&
          desplazamientoFiltradoM >= umbralMovimientoReal &&
          desplazamientoFiltradoM <= maxSaltoValidoM) {
        _distanciaRealM += desplazamientoFiltradoM;
      }

      if (!_brujulaDisponible && p.speed > 1.0 && p.heading >= 0) {
        final delta = ((p.heading - _rumboGrados + 540) % 360) - 180;
        _rumboGrados = (_rumboGrados + delta * 0.35 + 360) % 360;
        _rumboNotifier.value = _rumboGrados;
        _rumboValido = true;
      }

      for (final pa in _paradas) {
        final poligono = pa.etiqueta == 'A'
            ? RutaContinental.rectanguloParadaA
            : RutaContinental.rectanguloParadaB;
        final d = RutaContinental.distanciaAlRectanguloMetros(
          filtrada,
          poligono,
        );
        _estados.putIfAbsent(pa.id, () => _Geocerca());
        _estados[pa.id]!.actualizar(
          distancia: d,
          accuracy: p.accuracy,
          radio: pa.radio,
        );
        // Evaluar estrictamente la posición filtrada por Kalman (nunca la cruda con rebote bajo techo)
        final ahoraDentro = pa.etiqueta == 'A'
            ? RutaContinental.estaEnZonaParadaA(filtrada, poligono)
            : RutaContinental.estaEnZonaParadaB(filtrada, poligono);
        _estados[pa.id]!.dentro = ahoraDentro;
        // Solo Parada A marca asistencia automática de entrada, exigiendo señal limpia (<= 14 m)
        // y 2 lecturas consecutivas dentro para evitar falsas asistencias dentro de la casa.
        if (pa.etiqueta == 'A') {
          if (ahoraDentro &&
              p.accuracy > 0 &&
              p.accuracy <= 14.0 &&
              permitirMarcarAsistencia) {
            _lecturasConsecutivasEnA++;
            if (_lecturasConsecutivasEnA >= 2) {
              paradaDetectadaParaAsistencia = pa;
            }
          } else {
            _lecturasConsecutivasEnA = 0;
          }
        }
      }

      if (fueReubicacion) {
        // Al reanclar en una nueva zona confirmada, reiniciar trazo para no cruzar edificios en línea recta
        _rastroUsuario
          ..clear()
          ..add(filtrada);
      } else if (lecturaValidaParaRecorrido) {
        if (_rastroUsuario.isEmpty) {
          _rastroUsuario.add(filtrada);
        } else {
          final d = ReglasAsistencia.calcularDistanciaMetros(
            lat1: _rastroUsuario.last.latitude,
            lon1: _rastroUsuario.last.longitude,
            lat2: filtrada.latitude,
            lon2: filtrada.longitude,
          );
          final umbralRastro = p.accuracy <= 10.0 ? 3.0 : umbralMovimientoReal;
          if (d >= umbralRastro && d <= maxSaltoValidoM) {
            _rastroUsuario.add(filtrada);
            if (_rastroUsuario.length > 500) _rastroUsuario.removeAt(0);
          }
        }
      }
    });

    if (paradaDetectadaParaAsistencia != null && !_marcandoAsistencia) {
      _registrarAsistenciaAlPisarRectangulo(
        parada: paradaDetectadaParaAsistencia!,
        punto: filtrada,
        precisionM: p.accuracy,
      );
    }

    if (_mapaListo && (_seguir || !_primerCentradoLocal)) {
      _primerCentradoLocal = true;
      _animarCamaraHacia(
        filtrada,
        zoom: math.max(_map.camera.zoom, 18.2),
      );
    }
  }

  // ---------- Control de Cámara y Selección ----------
  void _verRutaCompleta() {
    final pts = <LatLng>[
      ...RutaContinental.circuitoCompleto,
      ..._paradas.map((p) => p.punto),
    ];
    if (pts.length < 2 || !_mapaListo) return;
    _animCamara?.stop();
    setState(() {
      _seguir = false;
      _modoNavegacion = false;
    });
    _map.rotate(0.0);
    _map.fitCamera(
      CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(pts),
        padding: const EdgeInsets.fromLTRB(40, 180, 40, 260),
      ),
    );
  }

  void _centrarOpcion() {
    if (_posFiltrada != null && _mapaListo) {
      setState(() => _seguir = true);
      _animarCamaraHacia(
        _posFiltrada!,
        zoom: 18.4,
        rotacion: _modoNavegacion ? -_rumboGrados : 0.0,
        duracion: const Duration(milliseconds: 580),
      );
    } else {
      _verRutaCompleta();
    }
  }

  void _irAParada(_Parada p) {
    if (!_mapaListo) return;
    setState(() {
      _seguir = false;
      _modoNavegacion = false;
    });
    _animarCamaraHacia(
      p.punto,
      zoom: 18.6,
      rotacion: 0.0,
      duracion: const Duration(milliseconds: 580),
    );
  }

  Future<void> _registrarAsistenciaAlPisarRectangulo({
    required _Parada parada,
    required LatLng punto,
    required double precisionM,
  }) async {
    if (_marcandoAsistencia) return;
    // Solo un conductor autenticado puede autogenerar su propia asistencia por GPS;
    // nunca usar _vehiculoSeleccionado para no marcar por error al abrir el mapa como Admin/Inspector/Supervisor.
    if (!SesionService.instance.esConductor) return;
    final idCond = SesionService.instance.idConductor;
    if (idCond == null || idCond.isEmpty) return;

    _marcandoAsistencia = true;
    try {
      final hoy = DateTime.now().toIso8601String().substring(0, 10);
      final asistHoy =
          await AsistenciaRepo.instance.obtenerAsistenciaHoy(idCond, hoy);
      if (asistHoy == null) {
        final puntosBd = await DatabaseHelper.instance.obtenerPuntosControl(
          soloActivos: false,
        );
        String idPuntoReal = parada.id;
        if (puntosBd.isNotEmpty) {
          final pObj = puntosBd.firstWhere(
            (p) => parada.etiqueta == 'A'
                ? p['nombre'].toString().toLowerCase().contains('villadela')
                : !p['nombre'].toString().toLowerCase().contains('villadela'),
            orElse: () => puntosBd.first,
          );
          idPuntoReal = pObj['id_punto']?.toString() ?? parada.id;
        }

        final res = await AsistenciaRepo.instance.registrarAsistenciaGps(
          idConductor: idCond,
          idPunto: idPuntoReal,
          latitud: punto.latitude,
          longitud: punto.longitude,
          precisionM: precisionM,
          distanciaM: 0.0,
          esMock: false,
          horaSateliteConfiable: true,
        );
        if (res.exito && mounted) {
          HapticFeedback.heavyImpact();
          await _cargarFlotaConductores();
          if (!mounted) return;
          ScaffoldMessenger.of(context)
            ..clearSnackBars()
            ..showSnackBar(
              SnackBar(
                behavior: SnackBarBehavior.floating,
                backgroundColor: res.esTardanza
                    ? const Color(0xFFD97706)
                    : _kVerdeContinental,
                content: Text(
                  res.esTardanza
                      ? '¡Punto de control (${parada.nombre})! Tardanza registrada (+${res.vueltasCastigo} vueltas de castigo).'
                      : '¡Estás en el punto de control (${parada.nombre})! Asistencia marcada: A tiempo.',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            );
        }
      }
    } catch (_) {
    } finally {
      _marcandoAsistencia = false;
    }
  }

  double? _distanciaDispositivoAParada(_Parada p) {
    if (_posFiltrada == null) return null;
    final poligono = p.etiqueta == 'A'
        ? RutaContinental.rectanguloParadaA
        : RutaContinental.rectanguloParadaB;
    return RutaContinental.distanciaAlRectanguloMetros(_posFiltrada!, poligono);
  }

  String _fmt(double m) => m < 1000
      ? '${m.toStringAsFixed(0)} m'
      : '${(m / 1000).toStringAsFixed(2)} km';

  // ---------- Capas del Mapa ----------
  Widget _construirMapa() {
    final centroInicial = RutaContinental.paradaAVilladela;
    final esHibrido = _estilo == _Estilo.hibrido;
    final esOscuro = _estilo == _Estilo.oscuro;

    return FlutterMap(
      mapController: _map,
      options: MapOptions(
        initialCenter: centroInicial,
        initialZoom: 18.0,
        maxZoom: 21,
        onMapReady: () {
          _mapaListo = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            if (_posFiltrada != null && _seguir) {
              _primerCentradoLocal = true;
              _animarCamaraHacia(_posFiltrada!, zoom: 18.4);
            } else if (!SesionService.instance.esConductor) {
              _verRutaCompleta();
            }
          });
        },
        onPositionChanged: (camera, hasGesture) {
          if (hasGesture) {
            _animCamara?.stop();
            if (_seguir || _modoNavegacion) {
              setState(() {
                _seguir = false;
                _modoNavegacion = false;
              });
            }
          }
        },
      ),
      children: [
        // 1. Capa base HD 100% gratis y sin API Key:
        //    - Híbrido: Satélite Esri HD + calles/referencias Esri
        //    - Calles: OpenStreetMap nítido hasta zoom 19
        //    - Nocturno: OpenStreetMap con filtro oscuro estilo Uber/Waze Night
        if (esHibrido) ...[
          TileLayer(
            urlTemplate:
                'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}',
            userAgentPackageName: 'com.example.continental',
            maxNativeZoom: 19,
            maxZoom: 21,
          ),
          TileLayer(
            urlTemplate:
                'https://server.arcgisonline.com/ArcGIS/rest/services/Reference/World_Transportation/MapServer/tile/{z}/{y}/{x}',
            userAgentPackageName: 'com.example.continental',
            maxNativeZoom: 17,
            maxZoom: 21,
          ),
          TileLayer(
            urlTemplate:
                'https://server.arcgisonline.com/ArcGIS/rest/services/Reference/World_Boundaries_and_Places/MapServer/tile/{z}/{y}/{x}',
            userAgentPackageName: 'com.example.continental',
            maxNativeZoom: 17,
            maxZoom: 21,
          ),
        ] else if (esOscuro)
          TileLayer(
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            userAgentPackageName: 'com.example.continental',
            maxNativeZoom: 19,
            maxZoom: 21,
            tileBuilder: (context, tileWidget, tile) => ColorFiltered(
              colorFilter: const ColorFilter.matrix(<double>[
                -0.88, 0, 0, 0, 228,
                0, -0.88, 0, 0, 232,
                0, 0, -0.82, 0, 240,
                0, 0, 0, 1, 0,
              ]),
              child: tileWidget,
            ),
          )
        else
          TileLayer(
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            userAgentPackageName: 'com.example.continental',
            maxNativeZoom: 19,
            maxZoom: 21,
          ),

        // 2. Ruta oficial del sindicato rediseñada estilo Google Maps (sombra + casing + núcleo suave)
        PolylineLayer(
          polylines: [
            // Sombra proyectada de la ruta de Vuelta
            Polyline(
              points: _rutaVueltaSuave,
              strokeWidth: 11.5,
              color: Colors.black.withValues(alpha: 0.22),
              strokeCap: StrokeCap.round,
              strokeJoin: StrokeJoin.round,
            ),
            // Ruta de Vuelta (borde ámbar oscuro + centro dorado luminoso)
            Polyline(
              points: _rutaVueltaSuave,
              strokeWidth: 6.0,
              color: const Color(0xFFF59E0B),
              borderStrokeWidth: 2.2,
              borderColor: const Color(0xFF92400E),
              strokeCap: StrokeCap.round,
              strokeJoin: StrokeJoin.round,
            ),
            // Sombra proyectada de la ruta de Ida
            Polyline(
              points: _rutaIdaSuave,
              strokeWidth: 12.0,
              color: Colors.black.withValues(alpha: 0.25),
              strokeCap: StrokeCap.round,
              strokeJoin: StrokeJoin.round,
            ),
            // Ruta de Ida (borde verde profundo + centro esmeralda brillante)
            Polyline(
              points: _rutaIdaSuave,
              strokeWidth: 6.5,
              color: const Color(0xFF10B981),
              borderStrokeWidth: 2.4,
              borderColor: const Color(0xFF064E3B),
              strokeCap: StrokeCap.round,
              strokeJoin: StrokeJoin.round,
            ),
          ],
        ),

        // 3. Flechas direccionales (›) sobre la calzada indicando sentido de Ida y Vuelta
        MarkerLayer(
          markers: [
            for (final f in _flechasVuelta)
              _marcadorFlechaRuta(f.punto, f.rumboGrados, const Color(0xFFB45309)),
            for (final f in _flechasIda)
              _marcadorFlechaRuta(f.punto, f.rumboGrados, const Color(0xFF065F46)),
          ],
        ),

        // 4. Rastro GPS en vivo estilo Google Maps Active Route (crece suavemente a 60 fps detrás de la bolita)
        ValueListenableBuilder<LatLng?>(
          valueListenable: _posAnimadaNotifier,
          builder: (_, posAnim, _) {
            if (_rastroUsuario.isEmpty) return const SizedBox.shrink();
            final puntosVivos = List<LatLng>.from(_rastroUsuario);
            if (posAnim != null &&
                FiltroGpsKalman.distanciaMetros(puntosVivos.last, posAnim) <= 40.0) {
              puntosVivos.add(posAnim);
            }
            if (puntosVivos.length < 2) return const SizedBox.shrink();
            final curvaViva =
                FiltroGpsKalman.suavizarCurvaCatmullRom(puntosVivos, pasosPorSegmento: 3);
            return PolylineLayer(
              polylines: [
                // Halo azul exterior suave
                Polyline(
                  points: curvaViva,
                  strokeWidth: 13.5,
                  color: const Color(0xFF4285F4).withValues(alpha: 0.28),
                  strokeCap: StrokeCap.round,
                  strokeJoin: StrokeJoin.round,
                ),
                // Línea activa estilo Google Maps (borde #1558B0 + centro #4285F4)
                Polyline(
                  points: curvaViva,
                  strokeWidth: 6.0,
                  color: const Color(0xFF4285F4),
                  borderStrokeWidth: 2.6,
                  borderColor: const Color(0xFF1558B0),
                  strokeCap: StrokeCap.round,
                  strokeJoin: StrokeJoin.round,
                ),
              ],
            );
          },
        ),

        // 5. Geocercas Rectangulares Oficiales orientadas sobre la calle (Parada A y Parada B)
        PolygonLayer(
          polygons: [
            Polygon(
              points: RutaContinental.rectanguloParadaA,
              color: (_dispositivoEnParada('A')
                      ? _kVerdeActivo
                      : const Color(0xFF1A73E8))
                  .withValues(alpha: 0.22),
              borderColor: _dispositivoEnParada('A')
                  ? _kVerdeActivo
                  : const Color(0xFF1A73E8),
              borderStrokeWidth: 2.6,
            ),
            Polygon(
              points: RutaContinental.rectanguloParadaB,
              color: (_dispositivoEnParada('B') ? _kVerdeActivo : _kParadaB)
                  .withValues(alpha: 0.22),
              borderColor:
                  _dispositivoEnParada('B') ? _kVerdeActivo : _kParadaB,
              borderStrokeWidth: 2.6,
            ),
          ],
        ),

        // 6. Círculo de precisión estilo Google Maps animado a 60 fps
        ValueListenableBuilder<LatLng?>(
          valueListenable: _posAnimadaNotifier,
          builder: (_, posAnim, _) {
            final pt = posAnim ?? _posFiltrada;
            if (pt == null) return const SizedBox.shrink();
            return CircleLayer(
              circles: [
                CircleMarker(
                  point: pt,
                  radius: (_ubicacionRemota?.precisionM ??
                          _posUsuario?.accuracy ??
                          10)
                      .clamp(3.0, 35.0),
                  useRadiusInMeter: true,
                  color: const Color(0xFF4285F4).withValues(alpha: 0.14),
                  borderColor: const Color(0xFF4285F4).withValues(alpha: 0.55),
                  borderStrokeWidth: 1.4,
                ),
              ],
            );
          },
        ),

        // 7. Marcadores reales: Paradas A y B + Flota En Línea animada a 60 fps (o bolita/flecha individual)
        if (_modoFlotaEnLinea)
          ValueListenableBuilder<Map<String, _PoseFlotaVisual>>(
            valueListenable: _flotaAnimadaNotifier,
            builder: (_, poses, _) {
              final selId = _vehiculoSeleccionado?.idConductor;
              return MarkerLayer(
                markers: [
                  for (final p in _paradas) _marcadorParada(p),
                  for (final pose in poses.values)
                    _marcadorFlotaEnLinea(
                      pose,
                      seleccionado: pose.idConductor == selId,
                    ),
                ],
              );
            },
          )
        else
          ValueListenableBuilder<LatLng?>(
            valueListenable: _posAnimadaNotifier,
            builder: (_, posAnim, _) {
              final pt = posAnim ?? _posFiltrada;
              return MarkerLayer(
                markers: [
                  for (final p in _paradas) _marcadorParada(p),
                  if (pt != null) _marcadorUsuario(pt),
                ],
              );
            },
          ),
      ],
    );
  }

  Marker _marcadorFlechaRuta(LatLng punto, double rumboGrados, Color colorBorde) {
    return Marker(
      point: punto,
      width: 18,
      height: 18,
      child: IgnorePointer(
        child: Transform.rotate(
          angle: rumboGrados * math.pi / 180.0,
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.92),
              shape: BoxShape.circle,
              border: Border.all(color: colorBorde, width: 1.2),
              boxShadow: const [
                BoxShadow(
                  color: Colors.black26,
                  blurRadius: 2,
                  offset: Offset(0, 1),
                ),
              ],
            ),
            child: Icon(
              Icons.keyboard_arrow_up_rounded,
              color: colorBorde,
              size: 13,
            ),
          ),
        ),
      ),
    );
  }

  bool _dispositivoEnParada(String etiqueta) {
    final poligono = etiqueta == 'A'
        ? RutaContinental.rectanguloParadaA
        : RutaContinental.rectanguloParadaB;
    if (_posFiltrada != null) {
      return etiqueta == 'A'
          ? RutaContinental.estaEnZonaParadaA(_posFiltrada!, poligono)
          : RutaContinental.estaEnZonaParadaB(_posFiltrada!, poligono);
    }
    return false;
  }

  Marker _marcadorParada(_Parada p) {
    final dentro = _dispositivoEnParada(p.etiqueta);
    final esA = p.etiqueta == 'A';
    final colorParada = esA ? _kVerdeContinental : _kParadaB;

    return Marker(
      point: p.punto,
      width: 44,
      height: 44,
      child: GestureDetector(
        onTap: () => _irAParada(p),
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: colorParada,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2.8),
                boxShadow: [
                  BoxShadow(
                    color: colorParada.withValues(alpha: dentro ? 0.9 : 0.45),
                    blurRadius: dentro ? 18 : 8,
                    spreadRadius: dentro ? 3 : 0,
                  ),
                ],
              ),
              child: Text(
                p.etiqueta,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
                ),
              ),
            ),
            Positioned(
              top: 40,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(8),
                  border:
                      Border.all(color: const Color(0xFFE2E8F0), width: 1.0),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black26,
                      blurRadius: 4,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: Text(
                  p.nombre,
                  maxLines: 1,
                  style: const TextStyle(
                    color: _kTextoOscuro,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Marker _marcadorUsuario(LatLng punto) {
    return Marker(
      point: punto,
      width: 92,
      height: 92,
      child: UbicacionAzul(
        rumboGrados: _rumboGrados,
        rumboListenable: _rumboNotifier,
        rumboValido: _rumboValido,
        enMovimiento: _velocidadRealKmh >= 4.0 || _modoNavegacion,
        tamano: 92,
        tamanoPunto: 20,
      ),
    );
  }

  _VehiculoFlota? _buscarVehiculoPorId(String idConductor) {
    for (final v in _vehiculos) {
      if (v.idConductor == idConductor) return v;
    }
    return null;
  }

  /// Marcador ultraliviano animado suavemente para cada conductor EN LÍNEA en el mapa de flota.
  Marker _marcadorFlotaEnLinea(
    _PoseFlotaVisual pose, {
    required bool seleccionado,
  }) {
    final v = _buscarVehiculoPorId(pose.idConductor);
    final etiqueta = v != null
        ? '#${v.unidad} • ${v.primerNombre}'
        : 'En línea';
    final enMovimiento = pose.velocidadKmh >= 3.0;

    return Marker(
      point: pose.posicion,
      width: 126,
      height: seleccionado ? 112 : 76,
      child: GestureDetector(
        onTap: () => _seleccionarConductorFlota(pose.idConductor),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: seleccionado ? _kVerdeContinental : Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: seleccionado ? Colors.white : _kVerdeActivo,
                  width: seleccionado ? 1.5 : 1.2,
                ),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black26,
                    blurRadius: 4,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: seleccionado ? const Color(0xFF6EE7B7) : _kVerdeActivo,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      etiqueta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: seleccionado ? Colors.white : _kTextoOscuro,
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 2),
            if (seleccionado)
              SizedBox(
                width: 78,
                height: 78,
                child: UbicacionAzul(
                  rumboGrados: pose.rumboGrados,
                  rumboValido: true,
                  enMovimiento: enMovimiento,
                  tamano: 78,
                  tamanoPunto: 18,
                ),
              )
            else
              Transform.rotate(
                angle: pose.rumboGrados * math.pi / 180.0,
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: const Color(0xFF1A73E8),
                      width: 2.5,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black38,
                        blurRadius: 6,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Icon(
                    enMovimiento
                        ? Icons.navigation_rounded
                        : Icons.directions_car_filled_rounded,
                    color: const Color(0xFF1A73E8),
                    size: 18,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ---------- Interfaz de Usuario ----------
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      body: Stack(
        children: [
          Positioned.fill(child: _construirMapa()),

          // Panel Superior con Header y Alerta de Punto de Control
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _barraSuperior(),
                  if (_errorGps != null) _bannerError(_errorGps!),
                  if (!(_modoFlotaEnLinea && _vehiculoSeleccionado == null))
                    _tarjetaEstadoReal(),
                  if (_fueraDeRuta) _bannerFueraDeRuta(),
                ],
              ),
            ),
          ),

          // Controles flotantes a la derecha y Panel de Telemetría Real inferior
          Align(
            alignment: Alignment.bottomCenter,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                _botonesMapa(),
                _panelDatos(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _barraSuperior() {
    final v = _vehiculoSeleccionado;
    final esConductor = SesionService.instance.esConductor;
    final vistaFlotaGeneral = _modoFlotaEnLinea && v == null;
    final cantOnline = _enLineaActual.length;

    final titulo = vistaFlotaGeneral
        ? 'Flota GPS en Vivo'
        : (v != null
            ? (esConductor ? v.nombre : 'Móvil #${v.unidad} • ${v.nombre}')
            : 'Monitoreo GPS en Vivo');

    final esRemoto = _esSeguimientoRemoto;
    final rem = _ubicacionRemota;
    final precisionTxt = esRemoto
        ? (rem != null
            ? '${rem.esReciente ? "EN VIVO" : "Última"} (${rem.haceCuantoTexto}) • ±${rem.precisionM.toStringAsFixed(0)} m'
            : 'Esperando señal del celular…')
        : (_posUsuario != null
            ? '±${_posUsuario!.accuracy.toStringAsFixed(0)} m'
            : 'Buscando señal GPS…');

    final yaAsistio = v != null && v.estadoAsistencia != 'falta';
    final actTexto = !esRemoto && !vistaFlotaGeneral
        ? ActividadMovimientoService.instance.etiquetaAmigable
        : '';
    final actSufijo = actTexto.isNotEmpty ? ' • $actTexto' : '';
    final subtitulo = vistaFlotaGeneral
        ? (cantOnline == 0
            ? '0 conductores en línea'
            : (cantOnline == 1
                ? '1 conductor en línea • Tiempo real'
                : '$cantOnline conductores en línea • Tiempo real'))
        : (esRemoto
            ? precisionTxt
            : (v != null
                ? 'Asistencia: ${yaAsistio ? "Asistió (${v.horaMarcacion})" : "Sin marcar"} • GPS $precisionTxt$actSufijo'
                : 'GPS $precisionTxt$actSufijo'));

    final puntoVerdeActivo = vistaFlotaGeneral
        ? cantOnline > 0
        : _posFiltrada != null;

    return Row(
      children: [
        _botonRedondo(
          Icons.arrow_back_ios_new_rounded,
          () => Navigator.maybePop(context),
          fondo: _kVerdeContinental,
          colorIcono: Colors.white,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [_kVerdeContinental, _kVerdeOscuro],
              ),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: Colors.white24),
              boxShadow: const [
                BoxShadow(
                  color: Colors.black26,
                  blurRadius: 8,
                  offset: Offset(0, 3),
                ),
              ],
            ),
            child: Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: puntoVerdeActivo
                        ? _kVerdeActivo
                        : const Color(0xFF94A3B8),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        titulo,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 13.5,
                        ),
                      ),
                      Text(
                        subtitulo,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFE6F4F0),
                          fontWeight: FontWeight.w600,
                          fontSize: 10.5,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_modoFlotaEnLinea && v != null) ...[
                  const SizedBox(width: 6),
                  GestureDetector(
                    onTap: _volverAVistaFlotaTodos,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.20),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Text(
                        'Todos',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 11,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(width: 6),
        Tooltip(
          message: _nombreEstiloMapa,
          child: _botonRedondo(
            _estilo == _Estilo.hibrido
                ? Icons.layers_rounded
                : (_estilo == _Estilo.calles
                    ? Icons.dark_mode_rounded
                    : Icons.satellite_alt_rounded),
            _cambiarEstiloMapa,
            fondo: _estilo == _Estilo.oscuro
                ? const Color(0xFF1E293B)
                : Colors.white,
            colorIcono: _estilo == _Estilo.oscuro
                ? const Color(0xFF60A5FA)
                : _kVerdeContinental,
          ),
        ),
      ],
    );
  }

  Widget _botonRedondo(
    IconData icono,
    VoidCallback onTap, {
    Color? fondo,
    Color? colorIcono,
  }) {
    return Material(
      color: fondo ?? Colors.white,
      shape: const CircleBorder(),
      elevation: 2,
      shadowColor: Colors.black26,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(11),
          child: Icon(icono, color: colorIcono ?? _kVerdeContinental, size: 20),
        ),
      ),
    );
  }

  Widget _bannerFueraDeRuta() {
    final dist = _distanciaRutaM ?? 0.0;
    final esRemoto = _esSeguimientoRemoto;
    final nombreCorto = _vehiculoSeleccionado?.primerNombre ?? 'El conductor';
    final titulo = esRemoto
        ? 'Alerta: $nombreCorto salió de la ruta'
        : 'Alerta: Te saliste de la ruta oficial';
    final detalle =
        'A ${_fmt(dist)} de la línea oficial (tolerancia 20 m)';

    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFF59E0B), width: 1.5),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.10),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: const BoxDecoration(
              color: Color(0xFFF59E0B),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.alt_route_rounded,
              color: Colors.white,
              size: 16,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  titulo,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF92400E),
                    fontWeight: FontWeight.w800,
                    fontSize: 12.5,
                  ),
                ),
                Text(
                  detalle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFFB45309),
                    fontWeight: FontWeight.w600,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tarjetaEstadoReal() {
    final v = _vehiculoSeleccionado;
    final esRemoto = _esSeguimientoRemoto;
    final rem = _ubicacionRemota;
    final nombreCorto = v?.primerNombre ?? 'El conductor';

    final enA = _dispositivoEnParada('A');
    final enB = _dispositivoEnParada('B');
    final enPuntoControl = enA || enB;

    final dA = _paradas.isNotEmpty
        ? _distanciaDispositivoAParada(_paradas.first)
        : null;
    final dB = _paradas.length > 1
        ? _distanciaDispositivoAParada(_paradas.last)
        : null;

    final yaAsistio = v != null && v.estadoAsistencia != 'falta';
    final sinSenalRemota = esRemoto && rem == null;

    final Color bgCard = sinSenalRemota
        ? const Color(0xFFF1F5F9)
        : (enPuntoControl
            ? const Color(0xFFECFDF5)
            : const Color(0xFFFEF2F2));
    final Color borderCard = sinSenalRemota
        ? const Color(0xFFCBD5E1)
        : (enPuntoControl
            ? const Color(0xFF10B981)
            : const Color(0xFFFCA5A5));
    final Color iconBg = sinSenalRemota
        ? const Color(0xFF64748B)
        : (enPuntoControl
            ? const Color(0xFF10B981)
            : const Color(0xFFEF4444));
    final Color titleColor = sinSenalRemota
        ? const Color(0xFF334155)
        : (enPuntoControl
            ? const Color(0xFF065F46)
            : const Color(0xFF991B1B));

    final String tituloAlerta = esRemoto
        ? (sinSenalRemota
            ? 'Sin señal GPS en vivo'
            : (enPuntoControl
                ? '¡$nombreCorto está en el punto!'
                : '$nombreCorto está fuera de parada'))
        : (enPuntoControl
            ? '¡Estás en el punto de control!'
            : 'No estás en el punto de control');

    final String subtituloPrincipal = esRemoto
        ? (sinSenalRemota
            ? '$nombreCorto debe tener la app abierta con GPS'
            : (enA
                ? 'En Punto A • Cruce Villadela'
                : (enB
                    ? 'En Punto B • Teleférico Amarillo'
                    : (dA != null && dB != null
                        ? (dA <= dB
                            ? 'A ${_fmt(dA)} del Punto A (Cruce Villadela)'
                            : 'A ${_fmt(dB)} del Punto B (Teleférico)')
                        : 'Recibiendo GPS en tiempo real…'))))
        : (enA
            ? 'Punto A • Cruce Villadela'
            : (enB
                ? 'Punto B • Teleférico Amarillo - Mirador'
                : (dA != null && dB != null
                    ? (dA <= dB
                        ? 'Estás a ${_fmt(dA)} del Punto A (Cruce Villadela)'
                        : 'Estás a ${_fmt(dB)} del Punto B (Teleférico)')
                    : 'Obteniendo ubicación GPS del dispositivo…')));

    final pasoBTexto = esRemoto
        ? ((rem?.pasoPorParadaB ?? false) ? ' • Paso por B ✓' : '')
        : (UbicacionVivoService.instance.pasoPorParadaBLocal
            ? ' • Paso por B ✓'
            : '');

    final String subtituloAsistencia = esRemoto
        ? (rem != null
            ? 'GPS del celular (${rem.haceCuantoTexto}) • ${rem.velocidadKmh.toStringAsFixed(0)} km/h$pasoBTexto'
            : 'Actualizando cada 1.5 s desde Supabase…')
        : (enPuntoControl
            ? 'Asistencia marcada: Asistió${yaAsistio ? " (${v.horaMarcacion})" : ""}$pasoBTexto'
            : (yaAsistio
                ? 'Asistencia de hoy: Asistió (${v.horaMarcacion})$pasoBTexto'
                : 'Pisa el Punto A para marcar tu asistencia$pasoBTexto'));

    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: bgCard,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: borderCard,
          width: 1.8,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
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
            child: Icon(
              enPuntoControl
                  ? Icons.check_circle_rounded
                  : Icons.warning_amber_rounded,
              color: Colors.white,
              size: 24,
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tituloAlerta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: titleColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtituloPrincipal,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _kTextoOscuro,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  subtituloAsistencia,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: (enPuntoControl || yaAsistio)
                        ? const Color(0xFF047857)
                        : const Color(0xFFB91C1C),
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
            onTap: _centrarOpcion,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: _seguir ? _kVerdeContinental : Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: _kVerdeBorde),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _seguir
                        ? Icons.my_location_rounded
                        : Icons.location_searching_rounded,
                    color: _seguir ? Colors.white : _kVerdeContinental,
                    size: 14,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _seguir
                        ? 'Siguiendo'
                        : (_esSeguimientoRemoto ? 'Ubicar' : 'Mi GPS'),
                    style: TextStyle(
                      color: _seguir ? Colors.white : _kVerdeContinental,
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

  Widget _bannerError(String texto) {
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFB3261E),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          const Icon(Icons.gps_off, color: Colors.white, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              texto,
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ),
          TextButton(
            onPressed: _iniciarGps,
            child:
                const Text('Reintentar', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  Widget _botonesMapa() {
    final vistaFlotaGeneral =
        _modoFlotaEnLinea && _vehiculoSeleccionado == null;
    return Padding(
      padding: const EdgeInsets.only(right: 14, bottom: 8),
      child: Column(
        children: [
          if (!vistaFlotaGeneral) ...[
            Tooltip(
              message: _modoNavegacion
                  ? 'Salir de modo navegación'
                  : 'Modo navegación (rotar mapa)',
              child: _botonRedondo(
                _modoNavegacion
                    ? Icons.navigation_rounded
                    : Icons.explore_outlined,
                _alternarModoNavegacion,
                fondo:
                    _modoNavegacion ? const Color(0xFF1A73E8) : Colors.white,
                colorIcono:
                    _modoNavegacion ? Colors.white : const Color(0xFF1A73E8),
              ),
            ),
            const SizedBox(height: 8),
          ],
          _botonRedondo(
            Icons.zoom_out_map_rounded,
            _verRutaCompleta,
            fondo: Colors.white,
            colorIcono: _kVerdeContinental,
          ),
          const SizedBox(height: 8),
          _botonRedondo(
            vistaFlotaGeneral
                ? Icons.groups_rounded
                : (_seguir
                    ? Icons.my_location_rounded
                    : Icons.location_searching_rounded),
            vistaFlotaGeneral ? _encuadrarFlotaEnLinea : _centrarOpcion,
            fondo: (!vistaFlotaGeneral && _seguir)
                ? _kVerdeContinental
                : Colors.white,
            colorIcono: (!vistaFlotaGeneral && _seguir)
                ? Colors.white
                : _kVerdeContinental,
          ),
        ],
      ),
    );
  }

  Widget _panelDatos() {
    if (_modoFlotaEnLinea && _vehiculoSeleccionado == null) {
      return _panelFlotaEnLinea();
    }

    final v = _vehiculoSeleccionado;
    // Mostrar precisión real del celular remoto en modo seguimiento (en vez de "Sin GPS")
    final precisionActiva = _esSeguimientoRemoto
        ? _ubicacionRemota?.precisionM
        : _posUsuario?.accuracy;
    final precisionStr = precisionActiva != null
        ? '±${precisionActiva.toStringAsFixed(0)} m'
        : 'Sin GPS';
    final int vueltasBd = v?.vueltasHoy ?? _vueltasUsuario;
    final int vueltasVivo = _esSeguimientoRemoto
        ? math.max(
            _vueltasRemotasHoy ?? 0,
            _ubicacionRemota?.vueltasHoy ?? 0,
          )
        : UbicacionVivoService.instance.vueltasHoyLocal;
    final vueltasHoy = math.max(vueltasBd, vueltasVivo);

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 16,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      padding: EdgeInsets.fromLTRB(
        16,
        10,
        16,
        MediaQuery.of(context).padding.bottom > 0
            ? MediaQuery.of(context).padding.bottom + 6
            : 14,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 42,
            height: 4,
            decoration: BoxDecoration(
              color: const Color(0xFFCBD5E1),
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          if (_modoFlotaEnLinea) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: GestureDetector(
                onTap: _volverAVistaFlotaTodos,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE6F4F0),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.arrow_back_rounded,
                        size: 14,
                        color: _kVerdeContinental,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Ver todos en línea (${_enLineaActual.length})',
                        style: const TextStyle(
                          color: _kVerdeContinental,
                          fontWeight: FontWeight.w800,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),

          Row(
            children: [
              _dato(Icons.gps_fixed_rounded, precisionStr, 'Precisión GPS'),
              _dato(
                Icons.speed_rounded,
                '${_velocidadRealKmh.toStringAsFixed(1)} km/h',
                'Velocidad',
              ),
              _dato(
                Icons.repeat_rounded,
                '$vueltasHoy v.',
                'Vueltas hoy',
              ),
              _dato(
                Icons.route_rounded,
                _fmt(_distanciaRealM),
                'Recorrido GPS',
              ),
            ],
          ),
          const Divider(color: Color(0xFFE2E8F0), height: 20),
          if (_paradas.length >= 2) ...[
            _filaParadaDistancia(
              _paradas.first,
              _distanciaDispositivoAParada(_paradas.first),
            ),
            const SizedBox(height: 6),
            _filaParadaDistancia(
              _paradas.last,
              _distanciaDispositivoAParada(_paradas.last),
            ),
          ],
        ],
      ),
    );
  }

  /// Panel inferior liviano que muestra ÚNICAMENTE los conductores conectados EN LÍNEA ahora.
  Widget _panelFlotaEnLinea() {
    final activos = _enLineaActual;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 16,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      padding: EdgeInsets.fromLTRB(
        16,
        10,
        16,
        MediaQuery.of(context).padding.bottom > 0
            ? MediaQuery.of(context).padding.bottom + 8
            : 16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 42,
            height: 4,
            decoration: BoxDecoration(
              color: const Color(0xFFCBD5E1),
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: activos.isNotEmpty
                      ? _kVerdeActivo
                      : const Color(0xFF94A3B8),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Conductores en línea (${activos.length})',
                  style: const TextStyle(
                    color: _kTextoOscuro,
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                  ),
                ),
              ),
              if (activos.isNotEmpty)
                GestureDetector(
                  onTap: _encuadrarFlotaEnLinea,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE6F4F0),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Text(
                      'Encuadrar',
                      style: TextStyle(
                        color: _kVerdeContinental,
                        fontWeight: FontWeight.w800,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (activos.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: const Row(
                children: [
                  Icon(
                    Icons.wifi_tethering_off_rounded,
                    color: _kTextoMuted,
                    size: 22,
                  ),
                  SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Ningún conductor activo en este momento',
                          style: TextStyle(
                            color: _kTextoOscuro,
                            fontWeight: FontWeight.w700,
                            fontSize: 12.5,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Solo aparecen aquí los conductores que están usando la app.',
                          style: TextStyle(
                            color: _kTextoMuted,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            )
          else
            SizedBox(
              height: 82,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: activos.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (_, idx) {
                  final u = activos[idx];
                  final v = _buscarVehiculoPorId(u.idConductor);
                  final nombre = v?.nombre ?? 'Conductor';
                  final unidad = v?.unidad ?? '-';
                  final vueltas = math.max(
                    v?.vueltasHoy ?? 0,
                    u.vueltasHoy ?? 0,
                  );
                  return GestureDetector(
                    onTap: () => _seleccionarConductorFlota(u.idConductor),
                    child: Container(
                      width: 196,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: _kVerdeBorde, width: 1.3),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 38,
                            height: 38,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: _kVerdeContinental,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              '#$unidad',
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w900,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  nombre,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: _kTextoOscuro,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 12.5,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '${u.velocidadKmh.toStringAsFixed(0)} km/h • $vueltas v.',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: _kVerdeContinental,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 11,
                                  ),
                                ),
                                Text(
                                  'En vivo (${u.haceCuantoTexto})',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: _kTextoMuted,
                                    fontSize: 10,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _dato(
    IconData icono,
    String valor,
    String etiqueta,
  ) {
    return Expanded(
      child: Column(
        children: [
          Icon(icono, color: _kVerdeContinental, size: 20),
          const SizedBox(height: 3),
          Text(
            valor,
            style: const TextStyle(
              color: _kTextoOscuro,
              fontWeight: FontWeight.w900,
              fontSize: 15.5,
            ),
          ),
          Text(
            etiqueta,
            style: const TextStyle(
              color: _kTextoMuted,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _filaParadaDistancia(_Parada p, double? d) {
    final dentro = _dispositivoEnParada(p.etiqueta);
    final esA = p.etiqueta == 'A';
    final colorParada = esA ? _kVerdeContinental : _kParadaB;
    final colorEstado = dentro ? _kDentro : _kTextoMuted;

    return Row(
      children: [
        Container(
          width: 26,
          height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: colorParada, shape: BoxShape.circle),
          child: Text(
            p.etiqueta,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w900,
              fontSize: 12,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            p.nombre,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: _kTextoOscuro,
              fontWeight: FontWeight.w700,
              fontSize: 12.5,
            ),
          ),
        ),
        Text(
          d == null
              ? 'Esperando GPS…'
              : (dentro ? 'En parada • 0 m' : _fmt(d)),
          style: TextStyle(
            color: colorEstado,
            fontWeight: FontWeight.w800,
            fontSize: 13,
          ),
        ),
      ],
    );
  }
}
