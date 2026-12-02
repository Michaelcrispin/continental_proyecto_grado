import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import '../../core/filtro_gps_kalman.dart';
import '../../domain/ruta_continental.dart';
import '../../services/actividad_movimiento_service.dart';
import '../../services/asistencia_repo.dart';
import '../../services/database_helper.dart';
import '../../services/gps_service.dart';
import '../../services/sesion_service.dart';
import '../../services/supabase_sync_service.dart';
import '../../services/ubicacion_vivo_service.dart';
import '../../widgets/app_snackbar.dart';
import '../../widgets/ubicacion_azul.dart';

const _kVerdeOscuro = Color(0xFF02634C);
const _kMintBg = Color(0xFFE6F4F0);
const _kAmbar = Color(0xFFD97706);
const _kAmbarBg = Color(0xFFFEF3C7);
const _kAzulRect = Color(0xFF1A73E8);
const _kVerdeActivo = Color(0xFF10B981);

enum _EstiloMapaRuta { satelite, calles }

/// Vista oficial de la Ruta del Sindicato Continental (Grupo Trufi 101 - 127),
/// con Geocercas Rectangulares orientadas sobre Cruce Villadela (Parada A)
/// y Teleférico Amarillo - Mirador (Parada B).
class RutaOficialScreen extends StatefulWidget {
  const RutaOficialScreen({super.key});

  @override
  State<RutaOficialScreen> createState() => _RutaOficialScreenState();
}

class _RutaOficialScreenState extends State<RutaOficialScreen> {
  final MapController _mapController = MapController();
  final FiltroGpsKalman _kalman = FiltroGpsKalman();

  late final List<LatLng> _rutaIdaSuave;
  late final List<LatLng> _rutaVueltaSuave;
  late final List<({LatLng punto, double rumboGrados})> _flechasIda;
  late final List<({LatLng punto, double rumboGrados})> _flechasVuelta;

  _EstiloMapaRuta _estiloMapa = _EstiloMapaRuta.satelite;
  bool _mapaListo = false;

  LatLng? _miUbicacion;
  double _velocidadKmh = 0.0;
  double _rumboGrados = 0.0;
  bool _rumboValido = false;
  StreamSubscription<Position>? _subGps;

  bool _dentroRectanguloA = false;
  bool _dentroRectanguloB = false;
  int _lecturasEnA = 0;
  int _lecturasEnB = 0;
  bool _asistenciaMarcadaHoy = false;
  bool _pasoVilladelaRegistrado = false;
  bool _pasoTelefericoRegistrado = false;
  String? _horaUltimoPasoA;
  String? _nombreConductorActivo;
  String? _idConductorActivo;
  int _vueltasRegistradasHoy = 0;
  bool _procesandoEvento = false;
  DateTime? _ultimaVueltaTime;

  bool get _esConductor => SesionService.instance.esConductor;

  @override
  void initState() {
    super.initState();
    _rutaIdaSuave = FiltroGpsKalman.suavizarCurvaCatmullRom(
      RutaContinental.puntosIda,
      pasosPorSegmento: 3,
    );
    _rutaVueltaSuave = FiltroGpsKalman.suavizarCurvaCatmullRom(
      RutaContinental.puntosVuelta,
      pasosPorSegmento: 3,
    );
    _flechasIda = FiltroGpsKalman.generarFlechasRuta(
      _rutaIdaSuave,
      maxFlechas: 24,
    );
    _flechasVuelta = FiltroGpsKalman.generarFlechasRuta(
      _rutaVueltaSuave,
      maxFlechas: 24,
    );

    UbicacionVivoService.instance.vueltasActualizadasNotifier.addListener(
      _onActualizacionExterna,
    );
    SupabaseSyncService.instance.cambiosRemotosNotifier.addListener(
      _onActualizacionExterna,
    );

    _inicializarConductorYEstado();
    if (_esConductor) {
      _iniciarGpsEnVivo();
    }
  }

  @override
  void dispose() {
    UbicacionVivoService.instance.vueltasActualizadasNotifier.removeListener(
      _onActualizacionExterna,
    );
    SupabaseSyncService.instance.cambiosRemotosNotifier.removeListener(
      _onActualizacionExterna,
    );
    _subGps?.cancel();
    super.dispose();
  }

  void _onActualizacionExterna() {
    if (mounted) _inicializarConductorYEstado();
  }

  Future<void> _inicializarConductorYEstado() async {
    final idCond = _esConductor ? SesionService.instance.idConductor : null;
    final nombreCond = SesionService.instance.nombre;

    if (idCond != null && idCond.isNotEmpty) {
      final hoy = DateTime.now().toIso8601String().substring(0, 10);
      final asist = await AsistenciaRepo.instance.obtenerAsistenciaHoy(
        idCond,
        hoy,
      );
      final vueltas = await DatabaseHelper.instance.vueltasDetalle(
        idConductor: idCond,
        fecha: hoy,
      );

      if (mounted) {
        setState(() {
          _idConductorActivo = idCond;
          _nombreConductorActivo = nombreCond ?? 'Conductor';
          _asistenciaMarcadaHoy = asist != null;
          _pasoVilladelaRegistrado = asist != null;
          _pasoTelefericoRegistrado =
              UbicacionVivoService.instance.pasoPorParadaBLocal ||
              _pasoTelefericoRegistrado;
          _horaUltimoPasoA = asist?['hora_llegada']?.toString();
          _vueltasRegistradasHoy = vueltas.length;
        });
      }
    }
  }

  Future<void> _iniciarGpsEnVivo() async {
    final ok = await GpsService.instance.verificarPermisos();
    if (!ok || !mounted) return;
    _subGps = GpsService.instance
        .obtenerStreamPosicion(distanceFilterM: 0, usarForeground: false)
        .listen(
          (pos) {
            if (!mounted) return;
            _procesarPosicionFiltrada(pos);
          },
          onError: (err) {
            debugPrint('Error en stream GPS de Ruta Oficial: $err');
          },
        );
  }

  Future<void> _procesarPosicionFiltrada(Position pos) async {
    final cruda = LatLng(pos.latitude, pos.longitude);
    final senalLimpia = pos.accuracy > 0 && pos.accuracy <= 18.0;
    final enParada = senalLimpia &&
        (RutaContinental.estaEnZonaParadaA(cruda) ||
            RutaContinental.estaEnZonaParadaB(cruda));
    final actividad = ActividadMovimientoService.instance;
    final rumboIn = (pos.heading.isFinite && pos.heading >= 0)
        ? pos.heading
        : (_rumboValido ? _rumboGrados : null);

    var punto = _kalman.procesar(
      cruda,
      accuracyM: pos.accuracy,
      velocidadMs: pos.speed.isFinite && pos.speed > 0 ? pos.speed : 0.0,
      tiempo: DateTime.now(),
      rumboGrados: rumboIn,
      sensorQuieto: actividad.estaQuietoConfirmado,
      sensorEnMovimiento: actividad.estaEnMovimientoConfirmado,
      forzarEnParada: enParada,
    );
    if (_kalman.ultimoFueRechazado) return;

    final velKmh = pos.speed.isFinite && pos.speed >= 0.7 ? pos.speed * 3.6 : 0.0;
    if (pos.speed >= 2.8 && !enParada && !_kalman.ultimoFueReubicacion) {
      final mm = FiltroGpsKalman.evaluarYProyectarEnRuta(
        punto,
        RutaContinental.circuitoCompleto,
        toleranciaPegadoM: 15.0,
        umbralDesvioM: 20.0,
        fuerza: 0.85,
      );
      if (mm.pegadoARuta) punto = mm.posicionAjustada;
    }

    final enA = RutaContinental.estaEnZonaParadaA(punto);
    final enB = RutaContinental.estaEnZonaParadaB(punto);

    if (mounted) {
      setState(() {
        _miUbicacion = punto;
        _velocidadKmh = velKmh;
        if (pos.speed >= 1.0 && pos.heading.isFinite && pos.heading >= 0) {
          _rumboGrados = pos.heading;
          _rumboValido = true;
        }
        _dentroRectanguloA = enA;
        _dentroRectanguloB = enB;
      });
    }

    // Si UbicacionVivoService ya está contando en segundo plano, evitamos duplicar eventos
    if (UbicacionVivoService.instance.estaTransmitiendo) {
      return;
    }

    if (pos.accuracy <= 0 || pos.accuracy > 25.0) return;

    if (enA) {
      _lecturasEnA++;
      _lecturasEnB = 0;
      if (_lecturasEnA == 2) {
        await _alPisarRectanguloVilladela(
          punto: punto,
          precisionM: pos.accuracy,
        );
      }
    } else if (enB) {
      _lecturasEnB++;
      _lecturasEnA = 0;
      if (_lecturasEnB == 2) {
        await _alPisarRectanguloTeleferico();
      }
    } else {
      _lecturasEnA = 0;
      _lecturasEnB = 0;
    }
  }

  Future<void> _alPisarRectanguloVilladela({
    required LatLng punto,
    required double precisionM,
  }) async {
    if (_procesandoEvento) return;
    _procesandoEvento = true;

    try {
      HapticFeedback.heavyImpact();
      SystemSound.play(SystemSoundType.click);

      final ahora = DateTime.now();
      final horaStr =
          '${ahora.hour.toString().padLeft(2, '0')}:${ahora.minute.toString().padLeft(2, '0')}';

      String mensajeEvento =
          '¡Pasó por Parada A (Cruce Villadela) a las $horaStr!';

      if (_idConductorActivo != null && _idConductorActivo!.isNotEmpty) {
        if (!_asistenciaMarcadaHoy && precisionM <= 18.0) {
          final puntoOficial =
              await DatabaseHelper.instance.obtenerPuntoAsistencia();
          final idPunto = puntoOficial?['id_punto']?.toString() ?? '';

          if (idPunto.isNotEmpty) {
            final res = await AsistenciaRepo.instance.registrarAsistenciaGps(
              idConductor: _idConductorActivo!,
              idPunto: idPunto,
              latitud: punto.latitude,
              longitud: punto.longitude,
              precisionM: precisionM,
              distanciaM: 0.0,
              esMock: false,
              horaSateliteConfiable: true,
            );
            if (res.exito) {
              _asistenciaMarcadaHoy = true;
              final est =
                  res.asistencia?['estado']?.toString().toUpperCase() ??
                  'PRESENTE';
              mensajeEvento =
                  '¡Asistencia registrada ($est) y paso por Parada Cruce Villadela confirmado!';
            }
          }
        }

        final pasoCooldown = _ultimaVueltaTime == null ||
            ahora.difference(_ultimaVueltaTime!).inSeconds >= 120;
        if (_pasoTelefericoRegistrado && pasoCooldown) {
          await DatabaseHelper.instance.registrarVuelta(
            idConductor: _idConductorActivo!,
          );
          _ultimaVueltaTime = ahora;
          _pasoTelefericoRegistrado = false;
          _vueltasRegistradasHoy++;
          mensajeEvento =
              '¡Vuelta #$_vueltasRegistradasHoy completada en Cruce Villadela!';
        }
      }

      if (mounted) {
        setState(() {
          _pasoVilladelaRegistrado = true;
          _horaUltimoPasoA = horaStr;
        });
        AppSnackBar.exito(context, mensajeEvento);
      }
    } finally {
      _procesandoEvento = false;
    }
  }

  Future<void> _alPisarRectanguloTeleferico() async {
    if (_procesandoEvento || _pasoTelefericoRegistrado) return;
    _procesandoEvento = true;
    try {
      HapticFeedback.mediumImpact();
      SystemSound.play(SystemSoundType.click);

      if (mounted) {
        setState(() => _pasoTelefericoRegistrado = true);
        AppSnackBar.exito(
          context,
          '¡Paso por Parada B (Teleférico) registrado! Al regresar a Cruce Villadela sumará la vuelta.',
        );
      }
    } finally {
      _procesandoEvento = false;
    }
  }

  void _encuadrarRuta() {
    if (!_mapaListo) return;
    final bounds = LatLngBounds.fromPoints([
      ...RutaContinental.circuitoCompleto,
      ...RutaContinental.rectanguloParadaA,
      ...RutaContinental.rectanguloParadaB,
    ]);
    _mapController.fitCamera(
      CameraFit.bounds(
        bounds: bounds,
        padding: const EdgeInsets.symmetric(horizontal: 42, vertical: 65),
      ),
    );
  }

  void _enfocarParada(LatLng coord) {
    if (!_mapaListo) return;
    _mapController.move(coord, 18.0);
  }

  void _centrarEnMiGps() {
    if (!_esConductor) {
      _encuadrarRuta();
      return;
    }
    if (_miUbicacion != null && _mapaListo) {
      _mapController.move(_miUbicacion!, 17.8);
    } else {
      AppSnackBar.info(context, 'Obteniendo ubicación GPS del dispositivo...');
    }
  }

  @override
  Widget build(BuildContext context) {
    final topPadding = MediaQuery.of(context).padding.top;
    final esSat = _estiloMapa == _EstiloMapaRuta.satelite;

    double? distARectanguloA;
    double? distARectanguloB;
    if (_miUbicacion != null) {
      distARectanguloA = RutaContinental.distanciaAlRectanguloMetros(
        _miUbicacion!,
        RutaContinental.rectanguloParadaA,
      );
      distARectanguloB = RutaContinental.distanciaAlRectanguloMetros(
        _miUbicacion!,
        RutaContinental.rectanguloParadaB,
      );
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      body: Column(
        children: [
          _buildCurvedHeader(topPadding),
          Expanded(
            child: Stack(
              children: [
                FlutterMap(
                  mapController: _mapController,
                  options: MapOptions(
                    initialCenter: RutaContinental.paradaAVilladela,
                    initialZoom: 15.0,
                    maxZoom: 21.0,
                    onMapReady: () {
                      _mapaListo = true;
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (!mounted) return;
                        if (_esConductor && _miUbicacion != null) {
                          _mapController.move(_miUbicacion!, 17.6);
                        } else {
                          _encuadrarRuta();
                        }
                      });
                    },
                  ),
                  children: [
                    TileLayer(
                      urlTemplate: esSat
                          ? 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'
                          : 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.sindicato.continental.trufi',
                      maxNativeZoom: 19,
                      maxZoom: 21,
                    ),
                    if (esSat) ...[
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

                    // Trazado oficial suavizado (Catmull-Rom)
                    PolylineLayer(
                      polylines: [
                        Polyline(
                          points: _rutaVueltaSuave,
                          strokeWidth: 5.5,
                          color: _kAmbar.withValues(alpha: 0.90),
                          borderStrokeWidth: 2.0,
                          borderColor: const Color(0xFF92400E),
                          strokeCap: StrokeCap.round,
                          strokeJoin: StrokeJoin.round,
                        ),
                        Polyline(
                          points: _rutaIdaSuave,
                          strokeWidth: 5.5,
                          color: _kVerdeActivo.withValues(alpha: 0.92),
                          borderStrokeWidth: 2.0,
                          borderColor: _kVerdeOscuro,
                          strokeCap: StrokeCap.round,
                          strokeJoin: StrokeJoin.round,
                        ),
                      ],
                    ),

                    // Flechas direccionales sobre la ruta
                    MarkerLayer(
                      markers: [
                        for (final f in _flechasIda)
                          _marcadorFlechaRuta(
                            f.punto,
                            f.rumboGrados,
                            const Color(0xFF047857),
                          ),
                        for (final f in _flechasVuelta)
                          _marcadorFlechaRuta(
                            f.punto,
                            f.rumboGrados,
                            const Color(0xFFB45309),
                          ),
                      ],
                    ),

                    // Geocercas Rectangulares Oficiales
                    PolygonLayer(
                      polygons: [
                        Polygon(
                          points: RutaContinental.rectanguloParadaA,
                          color: (_dentroRectanguloA ? _kVerdeActivo : _kAzulRect)
                              .withValues(alpha: 0.25),
                          borderColor: _dentroRectanguloA
                              ? _kVerdeActivo
                              : _kAzulRect,
                          borderStrokeWidth: 2.8,
                        ),
                        Polygon(
                          points: RutaContinental.rectanguloParadaB,
                          color: (_dentroRectanguloB ? _kVerdeActivo : _kAmbar)
                              .withValues(alpha: 0.25),
                          borderColor:
                              _dentroRectanguloB ? _kVerdeActivo : _kAmbar,
                          borderStrokeWidth: 2.8,
                        ),
                      ],
                    ),

                    // Marcadores de Parada A, Parada B y GPS en vivo (solo modo Conductor)
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: RutaContinental.paradaAVilladela,
                          width: 155,
                          height: 62,
                          child: _buildPinOficial(
                            letra: 'A',
                            nombre: 'Cruce Villadela',
                            color: _dentroRectanguloA
                                ? _kVerdeActivo
                                : _kVerdeOscuro,
                            onTap: () => _enfocarParada(
                              RutaContinental.paradaAVilladela,
                            ),
                          ),
                        ),
                        Marker(
                          point: RutaContinental.paradaBTeleferico,
                          width: 155,
                          height: 62,
                          child: _buildPinOficial(
                            letra: 'B',
                            nombre: 'Teleférico Amarillo',
                            color: _kAmbar,
                            onTap: () => _enfocarParada(
                              RutaContinental.paradaBTeleferico,
                            ),
                          ),
                        ),
                        if (_esConductor && _miUbicacion != null)
                          Marker(
                            point: _miUbicacion!,
                            width: 82,
                            height: 82,
                            child: UbicacionAzul(
                              rumboGrados: _rumboGrados,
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

                // Selector Satélite / Calles
                Positioned(
                  top: 12,
                  right: 14,
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.12),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _buildBotonCapa(
                          icono: Icons.satellite_alt_rounded,
                          texto: 'Satélite',
                          activo: esSat,
                          onTap: () => setState(
                            () => _estiloMapa = _EstiloMapaRuta.satelite,
                          ),
                        ),
                        _buildBotonCapa(
                          icono: Icons.map_outlined,
                          texto: 'Calles',
                          activo: !esSat,
                          onTap: () => setState(
                            () => _estiloMapa = _EstiloMapaRuta.calles,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Controles rápidos
                Positioned(
                  top: 60,
                  right: 14,
                  child: Column(
                    children: [
                      _buildMiniFab(
                        icon: Icons.alt_route_rounded,
                        tooltip: 'Ver todo el circuito',
                        onTap: _encuadrarRuta,
                      ),
                      if (_esConductor) ...[
                        const SizedBox(height: 8),
                        _buildMiniFab(
                          icon: Icons.my_location_rounded,
                          tooltip: 'Mi ubicación GPS',
                          onTap: _centrarEnMiGps,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          _buildPanelFichaRuta(distARectanguloA, distARectanguloB),
        ],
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

  Widget _buildCurvedHeader(double topPadding) {
    final distKm = RutaContinental.distanciaCircuitoKm.toStringAsFixed(2);
    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: _kVerdeOscuro,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(32)),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, topPadding + 8, 16, 16),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  icon: const Icon(
                    Icons.arrow_back_ios_new_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                  tooltip: 'Volver',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: () => Navigator.pop(context),
                ),
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(
                        Icons.zoom_out_map_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                      tooltip: 'Ver circuito completo',
                      onPressed: _encuadrarRuta,
                    ),
                    const SizedBox(width: 4),
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(13),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.08),
                            blurRadius: 4,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Tooltip(
                        message:
                            SesionService.instance.nombre ?? 'Usuario actual',
                        child: const Icon(
                          Icons.person_rounded,
                          color: _kVerdeOscuro,
                          size: 24,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Ruta Oficial de Vueltas',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 21,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Villadela (A) ⇄ Teleférico Amarillo (B) • Circuito $distKm km',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11.5,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPanelFichaRuta(double? distA, double? distB) {
    final distKm = RutaContinental.distanciaCircuitoKm.toStringAsFixed(2);
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.08),
            blurRadius: 14,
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
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: _pasoVilladelaRegistrado
                  ? const Color(0xFFECFDF5)
                  : const Color(0xFFEFF6FF),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _pasoVilladelaRegistrado
                    ? const Color(0xFF10B981)
                    : const Color(0xFF93C5FD),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  _pasoVilladelaRegistrado
                      ? Icons.verified_rounded
                      : Icons.alt_route_rounded,
                  color: _pasoVilladelaRegistrado
                      ? const Color(0xFF059669)
                      : _kAzulRect,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _esConductor
                            ? (_pasoVilladelaRegistrado
                                ? 'Asistencia confirmada (${_horaUltimoPasoA ?? "Hoy"})'
                                : 'Circuito Oficial Grupo 101-127 Activo')
                            : 'Circuito Oficial Grupo Continental ($distKm km)',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: _pasoVilladelaRegistrado
                              ? const Color(0xFF065F46)
                              : const Color(0xFF1E3A8A),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        _esConductor
                            ? (_pasoVilladelaRegistrado
                                ? 'Conductor: ${_nombreConductorActivo ?? "Activo"} • Vueltas hoy: $_vueltasRegistradasHoy'
                                : 'A → B → A cuenta automáticamente tu vuelta y descuenta sanción')
                            : 'Ida ${RutaContinental.distanciaIdaKm.toStringAsFixed(2)} km • Regreso ${RutaContinental.distanciaVueltaKm.toStringAsFixed(2)} km • Toca A o B para enfocar',
                        style: TextStyle(
                          fontSize: 10.5,
                          color: _pasoVilladelaRegistrado
                              ? const Color(0xFF047857)
                              : const Color(0xFF1D4ED8),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _buildTarjetaParadaFija(
                  letra: 'A',
                  titulo: 'Cruce Villadela',
                  subtitulo: _dentroRectanguloA
                      ? '¡EN PARADA A!'
                      : 'Parada Oficial A',
                  coordenadas:
                      '${RutaContinental.paradaAVilladela.latitude.toStringAsFixed(5)}, ${RutaContinental.paradaAVilladela.longitude.toStringAsFixed(5)}',
                  distanciaActual: _esConductor ? distA : null,
                  color: _dentroRectanguloA ? _kVerdeActivo : _kAzulRect,
                  bgColor: _kMintBg,
                  onTap: () => _enfocarParada(RutaContinental.paradaAVilladela),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildTarjetaParadaFija(
                  letra: 'B',
                  titulo: 'Teleférico Amarillo',
                  subtitulo: _dentroRectanguloB
                      ? '¡EN PARADA B!'
                      : 'Parada Oficial B',
                  coordenadas:
                      '${RutaContinental.paradaBTeleferico.latitude.toStringAsFixed(5)}, ${RutaContinental.paradaBTeleferico.longitude.toStringAsFixed(5)}',
                  distanciaActual: _esConductor ? distB : null,
                  color: _kAmbar,
                  bgColor: _kAmbarBg,
                  onTap: () =>
                      _enfocarParada(RutaContinental.paradaBTeleferico),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTarjetaParadaFija({
    required String letra,
    required String titulo,
    required String subtitulo,
    required String coordenadas,
    required double? distanciaActual,
    required Color color,
    required Color bgColor,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: bgColor.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.45), width: 1.2),
        ),
        child: Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(7),
              ),
              alignment: Alignment.center,
              child: Text(
                letra,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  fontSize: 13,
                ),
              ),
            ),
            const SizedBox(width: 8),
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
                      fontWeight: FontWeight.w800,
                      fontSize: 12.5,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                  Text(
                    distanciaActual != null && distanciaActual > 0
                        ? 'A ${GpsService.formatearDistancia(distanciaActual)}'
                        : subtitulo,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: color,
                    ),
                  ),
                  Text(
                    coordenadas,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 9.5,
                      color: Color(0xFF64748B),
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

  Widget _buildPinOficial({
    required String letra,
    required String nombre,
    required Color color,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: color, width: 1.8),
              boxShadow: const [
                BoxShadow(
                  color: Colors.black26,
                  blurRadius: 4,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: 8,
                  backgroundColor: color,
                  child: Text(
                    letra,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    nombre,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFF0F172A),
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Icon(Icons.location_on_rounded, color: color, size: 30),
        ],
      ),
    );
  }

  Widget _buildBotonCapa({
    required IconData icono,
    required String texto,
    required bool activo,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: activo ? _kMintBg : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          children: [
            Icon(
              icono,
              size: 14,
              color: activo ? _kVerdeOscuro : const Color(0xFF64748B),
            ),
            const SizedBox(width: 4),
            Text(
              texto,
              style: TextStyle(
                color: activo ? _kVerdeOscuro : const Color(0xFF64748B),
                fontWeight: activo ? FontWeight.w800 : FontWeight.w600,
                fontSize: 11,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMiniFab({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      elevation: 3,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Tooltip(
          message: tooltip,
          child: SizedBox(
            width: 38,
            height: 38,
            child: Icon(icon, color: _kVerdeOscuro, size: 20),
          ),
        ),
      ),
    );
  }
}
