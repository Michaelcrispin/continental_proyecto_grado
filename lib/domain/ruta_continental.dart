import 'dart:math' as math;
import 'package:latlong2/latlong.dart';

/// Coordenadas y trazado vial oficial del Sindicato Mixto de Transporte Continental
/// Extraído de la grabación satelital completa Geo Tracker (5_nov_2026,_14_30_16.gpx):
/// - Ida (Parada A Cruce Villadela -> Parada B Teleférico Amarillo): 7.16 km (86 vértices)
/// - Vuelta (Parada B Teleférico Amarillo -> Parada A Cruce Villadela): 7.56 km (86 vértices)
/// - Circuito completo: 14.72 km
class RutaContinental {
  RutaContinental._();

  /// Parada A: Cruce Villadela / Inicio de Ruta (Waypoint oficial: Parada de ~3 min)
  static const LatLng paradaAVilladela = LatLng(-16.53454833, -68.19160500);

  /// Parada B: Teleférico Amarillo - Mirador / Punto de Retorno (Waypoint oficial: Parada de ~5 min)
  static const LatLng paradaBTeleferico = LatLng(-16.51834167, -68.15143667);

  /// Distancia oficial del circuito completo en kilómetros (14.72 km)
  static const double distanciaCircuitoKm = 14.72;
  static const double distanciaIdaKm = 7.16;
  static const double distanciaVueltaKm = 7.56;

  /// Trazado oficial de IDA: Parada A (Cruce Villadela) -> Parada B (Teleférico Amarillo)
  static const List<LatLng> puntosIda = [
    LatLng(-16.53454833, -68.19160500),
    LatLng(-16.53440167, -68.19140667),
    LatLng(-16.53426000, -68.19125167),
    LatLng(-16.53419167, -68.19121000),
    LatLng(-16.53426833, -68.19100833),
    LatLng(-16.53439833, -68.19085833),
    LatLng(-16.53471667, -68.19081333),
    LatLng(-16.53480833, -68.19076167),
    LatLng(-16.53486167, -68.19068000),
    LatLng(-16.53487833, -68.19035000),
    LatLng(-16.53498667, -68.19015833),
    LatLng(-16.53776500, -68.18627667),
    LatLng(-16.53790000, -68.18611833),
    LatLng(-16.53832333, -68.18589833),
    LatLng(-16.53839667, -68.18579667),
    LatLng(-16.53848667, -68.18533833),
    LatLng(-16.53857833, -68.18517667),
    LatLng(-16.54299333, -68.17902500),
    LatLng(-16.54318000, -68.17882833),
    LatLng(-16.54358000, -68.17857000),
    LatLng(-16.54374167, -68.17810500),
    LatLng(-16.54420167, -68.17753500),
    LatLng(-16.54446667, -68.17714167),
    LatLng(-16.54522667, -68.17623000),
    LatLng(-16.54533167, -68.17613000),
    LatLng(-16.54544833, -68.17609333),
    LatLng(-16.54557167, -68.17614000),
    LatLng(-16.54564167, -68.17626667),
    LatLng(-16.54561667, -68.17640667),
    LatLng(-16.54552833, -68.17650000),
    LatLng(-16.54518333, -68.17649500),
    LatLng(-16.54162667, -68.17524500),
    LatLng(-16.53964167, -68.17461000),
    LatLng(-16.53907167, -68.17437500),
    LatLng(-16.53890833, -68.17424667),
    LatLng(-16.53837333, -68.17362000),
    LatLng(-16.53735667, -68.17257500),
    LatLng(-16.53680667, -68.17190500),
    LatLng(-16.53678333, -68.17178000),
    LatLng(-16.53688333, -68.17167833),
    LatLng(-16.53710333, -68.17155167),
    LatLng(-16.53714167, -68.17145333),
    LatLng(-16.53678833, -68.17113500),
    LatLng(-16.53401833, -68.16911167),
    LatLng(-16.53145167, -68.16717833),
    LatLng(-16.53081167, -68.16674333),
    LatLng(-16.52866167, -68.16511667),
    LatLng(-16.52747500, -68.16428333),
    LatLng(-16.52600667, -68.16318667),
    LatLng(-16.52582500, -68.16301500),
    LatLng(-16.52364000, -68.16141667),
    LatLng(-16.52354833, -68.16133167),
    LatLng(-16.52355167, -68.16120833),
    LatLng(-16.52401500, -68.16061833),
    LatLng(-16.52406167, -68.16053000),
    LatLng(-16.52404167, -68.16042500),
    LatLng(-16.52331667, -68.15984500),
    LatLng(-16.52334333, -68.15973000),
    LatLng(-16.52347000, -68.15953333),
    LatLng(-16.52394833, -68.15890333),
    LatLng(-16.52391667, -68.15879667),
    LatLng(-16.52378500, -68.15865167),
    LatLng(-16.52380167, -68.15853833),
    LatLng(-16.52430167, -68.15728833),
    LatLng(-16.52440000, -68.15699167),
    LatLng(-16.52441000, -68.15679167),
    LatLng(-16.52303833, -68.15619667),
    LatLng(-16.52218500, -68.15577667),
    LatLng(-16.52162167, -68.15561667),
    LatLng(-16.52131833, -68.15547667),
    LatLng(-16.52125833, -68.15537833),
    LatLng(-16.52127000, -68.15524500),
    LatLng(-16.52144833, -68.15474833),
    LatLng(-16.52214833, -68.15302000),
    LatLng(-16.52212000, -68.15291500),
    LatLng(-16.52111833, -68.15241167),
    LatLng(-16.51911667, -68.15160833),
    LatLng(-16.51782333, -68.15101500),
    LatLng(-16.51771333, -68.15103333),
    LatLng(-16.51776000, -68.15113000),
    LatLng(-16.51840167, -68.15142667),
    LatLng(-16.51834167, -68.15143667),
  ];

  /// Trazado oficial de VUELTA: Parada B (Teleférico Amarillo) -> Parada A (Cruce Villadela)
  static const List<LatLng> puntosVuelta = [
    LatLng(-16.51834167, -68.15143667),
    LatLng(-16.51837833, -68.15132167),
    LatLng(-16.51832333, -68.15123333),
    LatLng(-16.51811833, -68.15118167),
    LatLng(-16.51782167, -68.15099500),
    LatLng(-16.51772833, -68.15099667),
    LatLng(-16.51773500, -68.15109833),
    LatLng(-16.51813333, -68.15129833),
    LatLng(-16.51901000, -68.15167333),
    LatLng(-16.51920333, -68.15171000),
    LatLng(-16.51931500, -68.15169333),
    LatLng(-16.52089000, -68.15247833),
    LatLng(-16.52204833, -68.15296333),
    LatLng(-16.52212833, -68.15304833),
    LatLng(-16.52211833, -68.15318500),
    LatLng(-16.52167667, -68.15417833),
    LatLng(-16.52122000, -68.15533000),
    LatLng(-16.52125667, -68.15543000),
    LatLng(-16.52156500, -68.15560167),
    LatLng(-16.52411667, -68.15669167),
    LatLng(-16.52430167, -68.15680167),
    LatLng(-16.52436333, -68.15691000),
    LatLng(-16.52375167, -68.15851000),
    LatLng(-16.52374833, -68.15865000),
    LatLng(-16.52379833, -68.15874333),
    LatLng(-16.52389667, -68.15881167),
    LatLng(-16.52390500, -68.15892000),
    LatLng(-16.52355000, -68.15942833),
    LatLng(-16.52332500, -68.15986500),
    LatLng(-16.52340667, -68.15996333),
    LatLng(-16.52401167, -68.16041333),
    LatLng(-16.52405333, -68.16052000),
    LatLng(-16.52356167, -68.16126833),
    LatLng(-16.52356833, -68.16138833),
    LatLng(-16.53063667, -68.16663833),
    LatLng(-16.53073500, -68.16671667),
    LatLng(-16.53084500, -68.16689833),
    LatLng(-16.53143167, -68.16740333),
    LatLng(-16.53282667, -68.16840000),
    LatLng(-16.53448167, -68.16966500),
    LatLng(-16.53690167, -68.17143833),
    LatLng(-16.53692833, -68.17153000),
    LatLng(-16.53683333, -68.17162000),
    LatLng(-16.53526500, -68.17258167),
    LatLng(-16.53481167, -68.17277500),
    LatLng(-16.53450667, -68.17303167),
    LatLng(-16.53473500, -68.17317167),
    LatLng(-16.53775000, -68.17428833),
    LatLng(-16.54135167, -68.17548500),
    LatLng(-16.54373000, -68.17634167),
    LatLng(-16.54391167, -68.17643333),
    LatLng(-16.54400500, -68.17652833),
    LatLng(-16.54411833, -68.17673500),
    LatLng(-16.54417667, -68.17713667),
    LatLng(-16.54413667, -68.17735667),
    LatLng(-16.54403167, -68.17757667),
    LatLng(-16.54359333, -68.17810500),
    LatLng(-16.54322333, -68.17824167),
    LatLng(-16.54314000, -68.17837500),
    LatLng(-16.54310000, -68.17869333),
    LatLng(-16.54300333, -68.17891667),
    LatLng(-16.54208667, -68.18019833),
    LatLng(-16.54059667, -68.18217667),
    LatLng(-16.54009833, -68.18294333),
    LatLng(-16.53841833, -68.18529500),
    LatLng(-16.53831833, -68.18536500),
    LatLng(-16.53806833, -68.18541333),
    LatLng(-16.53794667, -68.18548333),
    LatLng(-16.53786833, -68.18561167),
    LatLng(-16.53782000, -68.18606500),
    LatLng(-16.53751000, -68.18656500),
    LatLng(-16.53545833, -68.18946000),
    LatLng(-16.53487000, -68.19025833),
    LatLng(-16.53465833, -68.19036167),
    LatLng(-16.53453667, -68.19037000),
    LatLng(-16.53444167, -68.19046167),
    LatLng(-16.53445167, -68.19068833),
    LatLng(-16.53451333, -68.19078833),
    LatLng(-16.53545167, -68.19169000),
    LatLng(-16.53595833, -68.19210667),
    LatLng(-16.53604833, -68.19228500),
    LatLng(-16.53602667, -68.19239000),
    LatLng(-16.53571500, -68.19270333),
    LatLng(-16.53480000, -68.19186500),
    LatLng(-16.53460167, -68.19161667),
    LatLng(-16.53454833, -68.19160500),
  ];

  /// Circuito completo continuo (Ida + Vuelta)
  static List<LatLng> get circuitoCompleto => [...puntosIda, ...puntosVuelta];

  /// Alias compatibles con el monitor de vueltas de castigo
  static List<LatLng> get puntosCrudosVueltaUno => puntosIda;
  static List<LatLng> get puntosCrudosVueltaDos => puntosVuelta;

  /// Geocerca Rectangular Oficial de Parada A (Cruce Villadela, ~75 m x 24 m orientada sobre toda la cuadra/fila de trufis hasta la esquina)
  static const List<LatLng> rectanguloParadaA = [
    LatLng(-16.53471919, -68.19163022),
    LatLng(-16.53425725, -68.19111863),
    LatLng(-16.53410031, -68.19127282),
    LatLng(-16.53456225, -68.19178442),
  ];

  /// Geocerca Rectangular Oficial de Parada B (Teleférico Amarillo - Mirador, ~192 m x 38 m
  /// cubriendo toda la avenida de retorno desde la rotonda superior hasta la unión inferior de carriles)
  static const List<LatLng> rectanguloParadaB = [
    LatLng(-16.51929165, -68.15153415),
    LatLng(-16.51769884, -68.15084684),
    LatLng(-16.51756835, -68.15117585),
    LatLng(-16.51916116, -68.15186316),
  ];

  /// Verifica si [p] está en el Punto A (Cruce Villadela) usando el rectángulo oficial
  /// o dentro de 14 m del waypoint central de la parada.
  static bool estaEnZonaParadaA(LatLng p, [List<LatLng>? poligonoCustom]) {
    final poly = poligonoCustom ?? rectanguloParadaA;
    if (estaDentroDeRectangulo(p, poly, margenMetros: 4.0)) return true;
    return _distanciaMetros(p, paradaAVilladela) <= 14.0;
  }

  /// Verifica si [p] está en el Punto B (Teleférico Amarillo - Mirador) usando el rectángulo oficial
  /// o dentro de 14 m del waypoint central de la parada.
  static bool estaEnZonaParadaB(LatLng p, [List<LatLng>? poligonoCustom]) {
    final poly = poligonoCustom ?? rectanguloParadaB;
    if (estaDentroDeRectangulo(p, poly, margenMetros: 4.0)) return true;
    return _distanciaMetros(p, paradaBTeleferico) <= 14.0;
  }

  /// Retorna la distancia mínima en metros desde [p] al trazado oficial del circuito (Ida y Vuelta).
  static double distanciaAlCorredorVueltasMetros(LatLng p) {
    final ruta = circuitoCompleto;
    if (ruta.length < 2) return double.infinity;
    const latScale = 111320.0;
    final lonScale = 111320.0 * math.cos(p.latitude * math.pi / 180.0);
    double minD = double.infinity;
    for (int i = 0; i < ruta.length - 1; i++) {
      final a = ruta[i];
      final b = ruta[i + 1];
      final px = (p.longitude - a.longitude) * lonScale;
      final py = (p.latitude - a.latitude) * latScale;
      final bx = (b.longitude - a.longitude) * lonScale;
      final by = (b.latitude - a.latitude) * latScale;
      final len2 = bx * bx + by * by;
      final t = len2 == 0 ? 0.0 : ((px * bx + py * by) / len2).clamp(0.0, 1.0);
      final dx = px - t * bx;
      final dy = py - t * by;
      final d = math.sqrt(dx * dx + dy * dy);
      if (d < minD) minD = d;
    }
    return minD;
  }

  /// Retorna el rectángulo de Parada A, trasladándolo si [centroCustom] fue movido
  /// manualmente respecto a la coordenada oficial.
  static List<LatLng> obtenerRectanguloParadaA([LatLng? centroCustom]) {
    if (centroCustom == null) return rectanguloParadaA;
    final dLat = centroCustom.latitude - paradaAVilladela.latitude;
    final dLon = centroCustom.longitude - paradaAVilladela.longitude;
    if (dLat.abs() < 0.0002 && dLon.abs() < 0.0002) return rectanguloParadaA;
    // Si viene la coordenada temporal corta de casa (-16.57568833), usar el rectángulo oficial largo
    if ((centroCustom.latitude - (-16.57568833)).abs() < 0.01) {
      return rectanguloParadaA;
    }
    return rectanguloParadaA
        .map((p) => LatLng(p.latitude + dLat, p.longitude + dLon))
        .toList();
  }

  /// Retorna el rectángulo de Parada B, trasladándolo si [centroCustom] fue movido
  /// manualmente respecto a la coordenada oficial.
  static List<LatLng> obtenerRectanguloParadaB([LatLng? centroCustom]) {
    if (centroCustom == null) return rectanguloParadaB;
    final dLat = centroCustom.latitude - paradaBTeleferico.latitude;
    final dLon = centroCustom.longitude - paradaBTeleferico.longitude;
    if (dLat.abs() < 0.0002 && dLon.abs() < 0.0002) return rectanguloParadaB;
    // Si viene la coordenada temporal corta de casa (-16.57617500), usar el rectángulo oficial largo
    if ((centroCustom.latitude - (-16.57617500)).abs() < 0.01) {
      return rectanguloParadaB;
    }
    return rectanguloParadaB
        .map((p) => LatLng(p.latitude + dLat, p.longitude + dLon))
        .toList();
  }

  /// Determina si el punto GPS [p] está estrictamente dentro del polígono/rectángulo [poligono].
  static bool estaDentroDeRectangulo(
    LatLng p,
    List<LatLng> poligono, {
    double margenMetros = 0.0,
  }) {
    if (_puntoEnPoligono(p, poligono)) return true;
    if (margenMetros <= 0) return false;
    return distanciaAlRectanguloMetros(p, poligono) <= margenMetros;
  }

  /// Algoritmo Ray-Casting para verificar si [p] cae dentro de [poligono].
  static bool _puntoEnPoligono(LatLng p, List<LatLng> poligono) {
    bool dentro = false;
    for (int i = 0, j = poligono.length - 1; i < poligono.length; j = i++) {
      final xi = poligono[i].longitude;
      final yi = poligono[i].latitude;
      final xj = poligono[j].longitude;
      final yj = poligono[j].latitude;

      final intersecta = ((yi > p.latitude) != (yj > p.latitude)) &&
          (p.longitude <
              (xj - xi) * (p.latitude - yi) / ((yj - yi) == 0 ? 1e-12 : (yj - yi)) +
                  xi);
      if (intersecta) dentro = !dentro;
    }
    return dentro;
  }

  /// Calcula la distancia en metros desde el punto [p] hasta el borde más cercano
  /// del rectángulo [poligono]. Si ya está adentro, devuelve 0.0.
  static double distanciaAlRectanguloMetros(LatLng p, List<LatLng> poligono) {
    if (_puntoEnPoligono(p, poligono)) return 0.0;

    const latScale = 111320.0;
    final lonScale = 111320.0 * math.cos(p.latitude * math.pi / 180.0);

    double minD = double.infinity;
    for (int i = 0; i < poligono.length; i++) {
      final a = poligono[i];
      final b = poligono[(i + 1) % poligono.length];

      final px = (p.longitude - a.longitude) * lonScale;
      final py = (p.latitude - a.latitude) * latScale;
      final bx = (b.longitude - a.longitude) * lonScale;
      final by = (b.latitude - a.latitude) * latScale;

      final len2 = bx * bx + by * by;
      final t = len2 == 0 ? 0.0 : ((px * bx + py * by) / len2).clamp(0.0, 1.0);
      final dx = px - t * bx;
      final dy = py - t * by;
      final dist = math.sqrt(dx * dx + dy * dy);
      if (dist < minD) minD = dist;
    }
    return minD;
  }

  static double _distanciaMetros(LatLng a, LatLng b) {
    const latScale = 111320.0;
    final lonScale = 111320.0 * math.cos(a.latitude * math.pi / 180.0);
    final dx = (b.longitude - a.longitude) * lonScale;
    final dy = (b.latitude - a.latitude) * latScale;
    return math.sqrt(dx * dx + dy * dy);
  }
}
