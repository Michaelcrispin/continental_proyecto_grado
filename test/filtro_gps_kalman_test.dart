import 'package:continental/core/filtro_gps_kalman.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

void main() {
  group('FiltroGpsKalman anti-teletransporte, actividad y map matching', () {
    test('mantiene quieto el marcador ante micro-vibración en reposo (<3.5 m)', () {
      final filtro = FiltroGpsKalman();
      final t0 = DateTime(2026, 12, 1, 14, 0, 0);
      const origen = LatLng(-16.575688, -68.237645);

      final p0 = filtro.procesar(
        origen,
        accuracyM: 12.0,
        velocidadMs: 0.0,
        tiempo: t0,
      );
      expect(p0, origen);

      const rebote2m = LatLng(-16.575670, -68.237645);
      final p1 = filtro.procesar(
        rebote2m,
        accuracyM: 15.0,
        velocidadMs: 0.0,
        tiempo: t0.add(const Duration(seconds: 1)),
      );
      expect(p1, origen);
      expect(filtro.ultimoFueRechazado, isFalse);
    });

    test('con Activity Recognition STILL congela rebotes bajo techo hasta 25 m', () {
      final filtro = FiltroGpsKalman();
      final t0 = DateTime(2026, 12, 1, 14, 0, 0);
      const origen = LatLng(-16.575688, -68.237645);
      filtro.procesar(origen, accuracyM: 15.0, velocidadMs: 0.0, tiempo: t0);

      // Rebote de ~14 metros estando físicamente quieto (STILL)
      const rebote14m = LatLng(-16.575562, -68.237645);
      final p1 = filtro.procesar(
        rebote14m,
        accuracyM: 16.0,
        velocidadMs: 0.0,
        sensorQuieto: true,
        tiempo: t0.add(const Duration(seconds: 2)),
      );
      expect(p1, origen);
    });

    test('con Activity Recognition WALKING libera el ancla a cielo abierto (±8 m) pero no con ruido bajo techo (±20 m)', () {
      final filtro = FiltroGpsKalman();
      final t0 = DateTime(2026, 12, 1, 14, 0, 0);
      const origen = LatLng(-16.575688, -68.237645);
      filtro.procesar(origen, accuracyM: 8.0, velocidadMs: 0.0, tiempo: t0);

      // Paso corto de ~3 metros afuera con buena señal (±8 m) + WALKING -> se mueve al toque
      const paso3m = LatLng(-16.575661, -68.237645);
      final p1 = filtro.procesar(
        paso3m,
        accuracyM: 8.0,
        velocidadMs: 0.0,
        sensorEnMovimiento: true,
        tiempo: t0.add(const Duration(seconds: 1)),
      );
      expect(FiltroGpsKalman.distanciaMetros(origen, p1), greaterThan(1.0));

      // Bajo techo con precisión mala (±20 m) y rebote de ~10 m a 0 km/h -> se queda congelado
      final filtroTecho = FiltroGpsKalman();
      filtroTecho.procesar(origen, accuracyM: 20.0, velocidadMs: 0.0, tiempo: t0);
      const rebote10m = LatLng(-16.575598, -68.237645);
      final pTecho = filtroTecho.procesar(
        rebote10m,
        accuracyM: 20.0,
        velocidadMs: 0.0,
        sensorEnMovimiento: true,
        tiempo: t0.add(const Duration(seconds: 2)),
      );
      expect(pTecho, origen);
    });

    test('predicción cinemática con velocidad + rumbo avanza suavemente hacia el Norte', () {
      final filtro = FiltroGpsKalman();
      final t0 = DateTime(2026, 12, 1, 14, 0, 0);
      const origen = LatLng(-16.575688, -68.237645);
      filtro.procesar(origen, accuracyM: 8.0, velocidadMs: 5.0, rumboGrados: 0.0, tiempo: t0);

      // 2 segundos después a 5 m/s rumbo Norte (0°): ~10 m al norte
      const lecturaNorte = LatLng(-16.575598, -68.237645);
      final p1 = filtro.procesar(
        lecturaNorte,
        accuracyM: 10.0,
        velocidadMs: 5.0,
        rumboGrados: 0.0,
        sensorEnMovimiento: true,
        tiempo: t0.add(const Duration(seconds: 2)),
      );
      final avance = FiltroGpsKalman.distanciaMetros(origen, p1);
      expect(avance, greaterThan(8.0));
      expect(p1.latitude, greaterThan(origen.latitude));
    });

    test('bloquea saltos imposibles de Wi-Fi/antena (116 m y 468 m en 0 km/h)', () {
      final filtro = FiltroGpsKalman();
      final t0 = DateTime(2026, 12, 1, 14, 0, 0);
      const origen = LatLng(-16.575688, -68.237645);
      filtro.procesar(origen, accuracyM: 16.0, velocidadMs: 0.0, tiempo: t0);

      const salto468m = LatLng(-16.571800, -68.235900);
      final p1 = filtro.procesar(
        salto468m,
        accuracyM: 16.0,
        velocidadMs: 0.0,
        tiempo: t0.add(const Duration(seconds: 2)),
      );
      expect(p1, origen);
      expect(filtro.ultimoFueRechazado, isTrue);

      const salto116m = LatLng(-16.574640, -68.237645);
      final p2 = filtro.procesar(
        salto116m,
        accuracyM: 5.0,
        velocidadMs: 0.0,
        tiempo: t0.add(const Duration(seconds: 4)),
      );
      expect(p2, origen);
      expect(filtro.ultimoFueRechazado, isTrue);
    });

    test('reancla limpiamente solo tras 3 lecturas coherentes en una nueva zona', () {
      final filtro = FiltroGpsKalman();
      final t0 = DateTime(2026, 12, 1, 14, 0, 0);
      const origen = LatLng(-16.575688, -68.237645);
      filtro.procesar(origen, accuracyM: 12.0, velocidadMs: 0.0, tiempo: t0);

      const nuevaZona = LatLng(-16.573000, -68.237645);
      filtro.procesar(nuevaZona, accuracyM: 10.0, velocidadMs: 0.0, tiempo: t0.add(const Duration(seconds: 1)));
      expect(filtro.ultimoFueRechazado, isTrue);
      expect(filtro.ultimoFueReubicacion, isFalse);

      filtro.procesar(const LatLng(-16.572990, -68.237645), accuracyM: 10.0, velocidadMs: 0.0, tiempo: t0.add(const Duration(seconds: 2)));
      expect(filtro.ultimoFueRechazado, isTrue);
      expect(filtro.ultimoFueReubicacion, isFalse);

      final p3 = filtro.procesar(const LatLng(-16.572985, -68.237645), accuracyM: 10.0, velocidadMs: 0.0, tiempo: t0.add(const Duration(seconds: 3)));
      expect(filtro.ultimoFueRechazado, isFalse);
      expect(filtro.ultimoFueReubicacion, isTrue);
      expect(FiltroGpsKalman.distanciaMetros(p3, nuevaZona), lessThan(5.0));
    });

    test('Map Matching pega con rampa suave <= 15 m (sin salto brusco en el borde) y alerta fueraDeRuta si > 20 m', () {
      const ruta = [
        LatLng(-16.575688, -68.237645),
        LatLng(-16.574688, -68.237645),
      ];

      // A ~7 m de la línea oficial -> se pega firme a la calzada
      const cerca7m = LatLng(-16.575188, -68.237579);
      final resCerca = FiltroGpsKalman.evaluarYProyectarEnRuta(
        cerca7m,
        ruta,
        toleranciaPegadoM: 15.0,
        umbralDesvioM: 20.0,
        fuerza: 0.85,
      );
      expect(resCerca.pegadoARuta, isTrue);
      expect(resCerca.fueraDeRuta, isFalse);
      expect(
        FiltroGpsKalman.distanciaMetros(cerca7m, resCerca.posicionAjustada),
        greaterThan(4.0),
      );

      // En el borde exacto (~14.5 m) -> la rampa desvanece el jalón (< 2 m, cero efecto resorte)
      const borde14m = LatLng(-16.575188, -68.237509);
      final resBorde = FiltroGpsKalman.evaluarYProyectarEnRuta(
        borde14m,
        ruta,
        toleranciaPegadoM: 15.0,
        umbralDesvioM: 20.0,
        fuerza: 0.85,
      );
      expect(resBorde.pegadoARuta, isTrue);
      expect(
        FiltroGpsKalman.distanciaMetros(borde14m, resBorde.posicionAjustada),
        lessThan(2.5),
      );

      // A ~45 m al este de la línea oficial -> debe alertar fueraDeRuta
      const lejos45m = LatLng(-16.575188, -68.237220);
      final resLejos = FiltroGpsKalman.evaluarYProyectarEnRuta(
        lejos45m,
        ruta,
        toleranciaPegadoM: 15.0,
        umbralDesvioM: 20.0,
        fuerza: 0.85,
      );
      expect(resLejos.pegadoARuta, isFalse);
      expect(resLejos.fueraDeRuta, isTrue);
      expect(resLejos.distanciaRutaMetros, greaterThan(35.0));
      expect(resLejos.posicionAjustada, lejos45m);
    });
  });
}
