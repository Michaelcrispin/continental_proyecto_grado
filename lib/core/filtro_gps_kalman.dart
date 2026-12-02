import 'dart:math' as math;
import 'package:latlong2/latlong.dart';

/// Resultado del Map Matching simplificado sobre la polilínea oficial de la ruta.
class ResultadoMapMatching {
  /// Coordenada final (pegada a la calle si estuvo dentro de la tolerancia, o la original si se desvió).
  final LatLng posicionAjustada;

  /// Distancia perpendicular mínima (en metros) desde el GPS hasta la línea oficial de la ruta.
  final double distanciaRutaMetros;

  /// Verdadero si el marcador quedó proyectado/pegado sobre la ruta oficial.
  final bool pegadoARuta;

  /// Verdadero si el conductor se alejó más allá del umbral de tolerancia (desvío de ruta).
  final bool fueraDeRuta;

  const ResultadoMapMatching({
    required this.posicionAjustada,
    required this.distanciaRutaMetros,
    required this.pegadoARuta,
    required this.fueraDeRuta,
  });
}

/// Motor de filtrado GPS profesional inspirado en Google Maps / Uber / Waze:
/// 1. Filtro Kalman con predicción cinemática (velocidad + rumbo) y ponderación por `accuracy`.
/// 2. Protección anti-teletransporte (bloquea saltos imposibles de Wi-Fi / antena celular).
/// 3. Integración con detección de actividad nativa (`STILL`, `WALKING`, `IN_VEHICLE`).
/// 4. Map Matching simplificado (proyección ortogonal sobre la polilínea oficial + detección de desvío).
class FiltroGpsKalman {
  double? _lat;
  double? _lon;
  double _varianza = -1.0; // sigma^2 en m^2
  int _ultimoMs = 0;

  // Confirmación anti-teletransporte: evita saltos de Wi-Fi / antena celular (ej. 100-500 m)
  // exigiendo 3 lecturas coherentes seguidas antes de aceptar un salto brusco de zona.
  LatLng? _saltoPendiente;
  int _conteoSaltoPendiente = 0;
  bool _ultimoFueRechazado = false;
  bool _ultimoFueReubicacion = false;

  /// Reinicia el estado interno del filtro (al cambiar de conductor o reiniciar GPS).
  void reiniciar() {
    _lat = null;
    _lon = null;
    _varianza = -1.0;
    _ultimoMs = 0;
    _saltoPendiente = null;
    _conteoSaltoPendiente = 0;
    _ultimoFueRechazado = false;
    _ultimoFueReubicacion = false;
  }

  LatLng? get posicionActual =>
      (_lat != null && _lon != null) ? LatLng(_lat!, _lon!) : null;

  /// Verdadero si la última lectura fue descartada por mala señal o salto imposible.
  bool get ultimoFueRechazado => _ultimoFueRechazado;

  /// Verdadero si la última lectura reancló el filtro tras confirmar 3 lecturas en una zona nueva
  /// (útil para no trazar líneas rectas falsas cruzando edificios ni sumar metros irreales).
  bool get ultimoFueReubicacion => _ultimoFueReubicacion;

  /// Procesa una lectura cruda [cruda] y retorna la coordenada estabilizada.
  ///
  /// - [accuracyM]: precisión reportada por Android/iOS en metros.
  /// - [velocidadMs]: velocidad en m/s (1 m/s = 3.6 km/h).
  /// - [tiempo]: timestamp de la lectura.
  /// - [rumboGrados]: dirección de movimiento (0°–360°) para predicción cinemática Kalman.
  /// - [sensorQuieto]: verdadero si Activity Recognition (`STILL`) confirma teléfono inmóvil.
  /// - [sensorEnMovimiento]: verdadero si Activity Recognition (`WALKING`/`IN_VEHICLE`) confirma movimiento.
  /// - [forzarEnParada]: si el punto cae dentro de Parada A/B, responde más rápido
  ///   para no retrasar la detección de llegada o vuelta.
  LatLng procesar(
    LatLng cruda, {
    required double accuracyM,
    required double velocidadMs,
    required DateTime tiempo,
    double? rumboGrados,
    bool? sensorQuieto,
    bool? sensorEnMovimiento,
    bool forzarEnParada = false,
  }) {
    final acc = accuracyM.clamp(3.0, 60.0);
    final ahoraMs = tiempo.millisecondsSinceEpoch;
    _ultimoFueRechazado = false;
    _ultimoFueReubicacion = false;

    // Primera lectura válida: inicializar filtro
    if (_varianza < 0 || _lat == null || _lon == null) {
      _lat = cruda.latitude;
      _lon = cruda.longitude;
      _varianza = acc * acc;
      _ultimoMs = ahoraMs;
      _saltoPendiente = null;
      _conteoSaltoPendiente = 0;
      return cruda;
    }

    final actual = LatLng(_lat!, _lon!);
    final distM = distanciaMetros(actual, cruda);
    final sigmaActual = math.sqrt(_varianza);
    final dtSeg = ((ahoraMs - _ultimoMs) / 1000.0).clamp(0.5, 30.0);

    // 1. Descartar picos de mala señal bajo techo si ya tenemos una posición confiable
    if (!forzarEnParada && acc > 35.0 && sigmaActual < 22.0) {
      _ultimoFueRechazado = true;
      return actual;
    }

    // 2. Filtro anti-teletransporte (bloquea saltos imposibles por Wi-Fi/antena celular)
    final bool actividadQuieta = sensorQuieto == true && velocidadMs < 1.2;
    // Solo liberar por sensor de actividad si hay buena precisión (<= 14 m) o velocidad GPS real
    // para evitar que sostener el celular en la mano bajo techo (±18-20 m) desbloquee el rebote.
    final bool actividadMovil =
        sensorEnMovimiento == true && (acc <= 14.0 || velocidadMs >= 0.8);
    final bool quieto = actividadQuieta || (!actividadMovil && velocidadMs < 0.55);

    final double maxDistPlausible = quieto
        ? (dtSeg <= 5.0 ? math.max(18.0, 10.0 * dtSeg) : math.min(28.0 * dtSeg, 120.0))
        : math.max(25.0, math.max(velocidadMs * 2.2, 28.0) * dtSeg);

    if (distM > maxDistPlausible) {
      if (_saltoPendiente != null &&
          distanciaMetros(_saltoPendiente!, cruda) <= 25.0) {
        _conteoSaltoPendiente++;
        _saltoPendiente = cruda;
        // Solo reanclar si 3 lecturas consecutivas coherentes y con precisión decente lo confirman
        if (_conteoSaltoPendiente >= 3 && acc <= 28.0) {
          _lat = cruda.latitude;
          _lon = cruda.longitude;
          _varianza = acc * acc;
          _ultimoMs = ahoraMs;
          _saltoPendiente = null;
          _conteoSaltoPendiente = 0;
          _ultimoFueReubicacion = true;
          return cruda;
        }
      } else {
        _saltoPendiente = cruda;
        _conteoSaltoPendiente = 1;
      }
      _ultimoFueRechazado = true;
      return actual;
    }

    // Lectura coherente con la posición actual: limpiar cualquier salto sospechoso previo
    _saltoPendiente = null;
    _conteoSaltoPendiente = 0;

    // 3. Congelado inteligente con Activity Recognition (`STILL`) o ancla de reposo por GPS
    if (!forzarEnParada && actividadQuieta) {
      // El sensor físico confirma que el teléfono no se mueve: congelar por completo contra rebotes (hasta 25 m)
      if (distM <= 25.0) {
        if (distM <= 8.0 && acc < sigmaActual * 0.70) {
          _lat = _lat! + (cruda.latitude - _lat!) * 0.25;
          _lon = _lon! + (cruda.longitude - _lon!) * 0.25;
          _varianza = (acc * acc + _varianza) * 0.5;
          _ultimoMs = ahoraMs;
          return LatLng(_lat!, _lon!);
        }
        return actual;
      }
    } else if (!forzarEnParada && quieto) {
      // Ancla proporcional al error real:
      // - A cielo abierto (±5-10 m): 3.5-5 m -> responde al toque al caminar.
      // - Bajo techo (±18-20 m): hasta 14-16 m -> bloquea el rebote y evita que "camine solo".
      final double radioRuido = acc <= 10.0
          ? math.max(3.5, acc * 0.50)
          : (acc * 0.72).clamp(6.0, 16.0);
      if (distM < radioRuido) {
        if (distM <= 6.0 && acc < sigmaActual * 0.75) {
          _lat = _lat! + (cruda.latitude - _lat!) * 0.25;
          _lon = _lon! + (cruda.longitude - _lon!) * 0.25;
          _varianza = (acc * acc + _varianza) * 0.5;
          _ultimoMs = ahoraMs;
          return LatLng(_lat!, _lon!);
        }
        return actual;
      }
    }

    // 4. Predicción cinemática Kalman: proyectar posición esperada usando velocidad + rumbo
    double predLat = _lat!;
    double predLon = _lon!;
    if (velocidadMs >= 0.8 &&
        rumboGrados != null &&
        rumboGrados.isFinite &&
        rumboGrados >= 0 &&
        dtSeg <= 6.0) {
      const latScale = 111320.0;
      final lonScale = 111320.0 * math.cos(_lat! * math.pi / 180.0);
      final rad = rumboGrados * math.pi / 180.0;
      final predDist = (velocidadMs * dtSeg).clamp(0.0, 25.0);
      final candLat = _lat! + (predDist * math.cos(rad)) / latScale;
      final candLon = _lon! + (predDist * math.sin(rad)) / lonScale;
      // Aplicar predicción solo si apunta de forma consistente hacia la medición (evita sobreimpulso en curvas)
      if (distanciaMetros(LatLng(candLat, candLon), cruda) <= distM + 8.0) {
        predLat = candLat;
        predLon = candLon;
      }
    }

    _ultimoMs = ahoraMs;
    final q = forzarEnParada
        ? math.max(velocidadMs * 1.5, 5.5)
        : (quieto ? 3.2 : math.max(velocidadMs * 1.6, 5.0));
    _varianza += dtSeg * q * q;

    // 5. Actualización Kalman combinando predicción cinemática + medición GPS ponderada por accuracy
    final r = forzarEnParada ? (acc * 0.45) * (acc * 0.45) : (acc * 0.8) * (acc * 0.8);
    final k = (_varianza / (_varianza + r)).clamp(0.38, 0.94);

    _lat = predLat + k * (cruda.latitude - predLat);
    _lon = predLon + k * (cruda.longitude - predLon);
    _varianza = (1.0 - k) * _varianza;

    return LatLng(_lat!, _lon!);
  }

  /// Map Matching simplificado gratuito con rampa suave (sin efecto resorte/ping-pong):
  /// Calcula la proyección ortogonal exacta sobre la polilínea [ruta] y evalúa:
  /// - Si distancia <= [toleranciaPegadoM] (ej. 15 m), pega suavemente el marcador sobre la calle
  ///   desvaneciendo la fuerza hacia 0 cerca del borde para evitar saltos bruscos.
  /// - Si distancia > [umbralDesvioM] (ej. 20 m), reporta `fueraDeRuta = true` con la distancia exacta.
  static ResultadoMapMatching evaluarYProyectarEnRuta(
    LatLng punto,
    List<LatLng> ruta, {
    double toleranciaPegadoM = 15.0,
    double umbralDesvioM = 20.0,
    double fuerza = 0.85,
  }) {
    if (ruta.length < 2) {
      return ResultadoMapMatching(
        posicionAjustada: punto,
        distanciaRutaMetros: 0.0,
        pegadoARuta: false,
        fueraDeRuta: false,
      );
    }

    const latScale = 111320.0;
    final lonScale = 111320.0 * math.cos(punto.latitude * math.pi / 180.0);

    double minD = double.infinity;
    LatLng? mejorProyeccion;

    for (int i = 0; i < ruta.length - 1; i++) {
      final a = ruta[i];
      final b = ruta[i + 1];

      final px = (punto.longitude - a.longitude) * lonScale;
      final py = (punto.latitude - a.latitude) * latScale;
      final bx = (b.longitude - a.longitude) * lonScale;
      final by = (b.latitude - a.latitude) * latScale;

      final len2 = bx * bx + by * by;
      final t = len2 == 0 ? 0.0 : ((px * bx + py * by) / len2).clamp(0.0, 1.0);
      final projX = t * bx;
      final projY = t * by;
      final dx = px - projX;
      final dy = py - projY;
      final dist = math.sqrt(dx * dx + dy * dy);

      if (dist < minD) {
        minD = dist;
        mejorProyeccion = LatLng(
          a.latitude + t * (b.latitude - a.latitude),
          a.longitude + t * (b.longitude - a.longitude),
        );
      }
    }

    if (mejorProyeccion == null || !minD.isFinite) {
      return ResultadoMapMatching(
        posicionAjustada: punto,
        distanciaRutaMetros: 0.0,
        pegadoARuta: false,
        fueraDeRuta: false,
      );
    }

    if (minD <= toleranciaPegadoM) {
      // Rampa progresiva: fuerza completa hasta el 60% de la tolerancia y desvanece suave a 0 en el borde
      // para eliminar por completo el salto brusco ("efecto resorte") al entrar o salir de la calle.
      final bordeSuave = toleranciaPegadoM * 0.60;
      final double factorRampa = minD <= bordeSuave
          ? 1.0
          : ((toleranciaPegadoM - minD) / (toleranciaPegadoM - bordeSuave))
              .clamp(0.0, 1.0);
      final f = (fuerza.clamp(0.0, 1.0)) * factorRampa;
      final ajustada = LatLng(
        punto.latitude + (mejorProyeccion.latitude - punto.latitude) * f,
        punto.longitude + (mejorProyeccion.longitude - punto.longitude) * f,
      );
      return ResultadoMapMatching(
        posicionAjustada: ajustada,
        distanciaRutaMetros: minD,
        pegadoARuta: true,
        fueraDeRuta: false,
      );
    }

    return ResultadoMapMatching(
      posicionAjustada: punto,
      distanciaRutaMetros: minD,
      pegadoARuta: false,
      fueraDeRuta: minD > umbralDesvioM,
    );
  }

  /// Proyecta suavemente [punto] hacia el segmento más cercano de [ruta] (Snap-to-Route
  /// estilo Waze/Google Maps) solo si está a <= [maxDistMetros] de la vía oficial.
  static LatLng snapToRouteSuave(
    LatLng punto,
    List<LatLng> ruta, {
    double maxDistMetros = 18.0,
    double fuerza = 0.85,
  }) {
    return evaluarYProyectarEnRuta(
      punto,
      ruta,
      toleranciaPegadoM: maxDistMetros,
      umbralDesvioM: maxDistMetros,
      fuerza: fuerza,
    ).posicionAjustada;
  }

  /// Calcula el rumbo en grados (0° = Norte, 90° = Este, 180° = Sur, 270° = Oeste)
  /// entre dos coordenadas para rotar suavemente la flecha de dirección del móvil.
  static double calcularRumboGrados(LatLng desde, LatLng hasta) {
    final lat1 = desde.latitude * math.pi / 180.0;
    final lat2 = hasta.latitude * math.pi / 180.0;
    final dLon = (hasta.longitude - desde.longitude) * math.pi / 180.0;
    final y = math.sin(dLon) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
    final brng = math.atan2(y, x) * 180.0 / math.pi;
    return (brng + 360.0) % 360.0;
  }

  /// Distancia planar rápida en metros entre dos coordenadas cercanas.
  static double distanciaMetros(LatLng a, LatLng b) {
    const latScale = 111320.0;
    final lonScale = 111320.0 * math.cos(a.latitude * math.pi / 180.0);
    final dx = (b.longitude - a.longitude) * lonScale;
    final dy = (b.latitude - a.latitude) * latScale;
    return math.sqrt(dx * dx + dy * dy);
  }

  /// Suaviza una polilínea GPS usando spline Catmull-Rom suave para eliminar
  /// esquinas quebradas y lograr trazos fluidos estilo Google Maps / Uber.
  static List<LatLng> suavizarCurvaCatmullRom(
    List<LatLng> puntos, {
    int pasosPorSegmento = 4,
  }) {
    if (puntos.length < 3 || pasosPorSegmento <= 1) {
      return List<LatLng>.from(puntos);
    }

    final resultado = <LatLng>[puntos.first];
    final n = puntos.length;
    for (int i = 0; i < n - 1; i++) {
      final p0 = i == 0 ? puntos[i] : puntos[i - 1];
      final p1 = puntos[i];
      final p2 = puntos[i + 1];
      final p3 = (i + 2 < n) ? puntos[i + 2] : puntos[i + 1];

      // Si hay un salto largo entre dos vértices (>80 m), unir recto sin curvar de más
      if (distanciaMetros(p1, p2) > 80.0) {
        resultado.add(p2);
        continue;
      }

      for (int s = 1; s <= pasosPorSegmento; s++) {
        final t = s / pasosPorSegmento;
        final t2 = t * t;
        final t3 = t2 * t;

        final lat = 0.5 *
            ((2 * p1.latitude) +
                (-p0.latitude + p2.latitude) * t +
                (2 * p0.latitude - 5 * p1.latitude + 4 * p2.latitude - p3.latitude) *
                    t2 +
                (-p0.latitude + 3 * p1.latitude - 3 * p2.latitude + p3.latitude) *
                    t3);
        final lon = 0.5 *
            ((2 * p1.longitude) +
                (-p0.longitude + p2.longitude) * t +
                (2 * p0.longitude -
                        5 * p1.longitude +
                        4 * p2.longitude -
                        p3.longitude) *
                    t2 +
                (-p0.longitude +
                        3 * p1.longitude -
                        3 * p2.longitude +
                        p3.longitude) *
                    t3);
        resultado.add(LatLng(lat, lon));
      }
    }
    return resultado;
  }

  /// Genera puntos espaciados uniformemente a lo largo de [ruta] con su rumbo exacto
  /// para dibujar flechas direccionales (`›`) estilo Google Maps sobre la calzada.
  static List<({LatLng punto, double rumboGrados})> generarFlechasRuta(
    List<LatLng> ruta, {
    int maxFlechas = 28,
  }) {
    if (ruta.length < 2) return const [];

    double largoTotal = 0.0;
    for (int i = 0; i < ruta.length - 1; i++) {
      largoTotal += distanciaMetros(ruta[i], ruta[i + 1]);
    }
    if (largoTotal < 18.0) return const [];

    final intervalo = math.max(24.0, largoTotal / math.min(maxFlechas, math.max(3, (largoTotal / 30.0).round())));
    final flechas = <({LatLng punto, double rumboGrados})>[];
    double acumulado = intervalo * 0.5;

    for (int i = 0; i < ruta.length - 1; i++) {
      final a = ruta[i];
      final b = ruta[i + 1];
      final segLen = distanciaMetros(a, b);
      if (segLen < 0.5) continue;

      final rumbo = calcularRumboGrados(a, b);
      while (acumulado <= segLen) {
        final t = (acumulado / segLen).clamp(0.0, 1.0);
        flechas.add((
          punto: LatLng(
            a.latitude + (b.latitude - a.latitude) * t,
            a.longitude + (b.longitude - a.longitude) * t,
          ),
          rumboGrados: rumbo,
        ));
        if (flechas.length >= maxFlechas) return flechas;
        acumulado += intervalo;
      }
      acumulado -= segLen;
    }

    return flechas;
  }
}
