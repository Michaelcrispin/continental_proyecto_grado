import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

import 'package:continental/services/traza_vuelta_service.dart';

void main() {
  group('TrazaVuelta serialización y compactación', () {
    test('codifica y decodifica fecha, horarios exactos, distancia y puntos', () {
      const original = TrazaVuelta(
        idVuelta: 'vuelta-123',
        idConductor: 'cond-456',
        fecha: '2026-12-01',
        horaSalida: '18:10',
        horaPasoB: '18:31',
        horaLlegada: '18:52',
        distanciaM: 14720.4,
        puntos: [
          LatLng(-16.534548, -68.191605),
          LatLng(-16.518342, -68.151437),
          LatLng(-16.534550, -68.191600),
        ],
      );

      final encoded = original.encode();
      final decoded = TrazaVuelta.decode(encoded);

      expect(decoded, isNotNull);
      expect(decoded!.idVuelta, 'vuelta-123');
      expect(decoded.idConductor, 'cond-456');
      expect(decoded.fecha, '2026-12-01');
      expect(decoded.horaSalida, '18:10');
      expect(decoded.horaPasoB, '18:31');
      expect(decoded.horaLlegada, '18:52');
      expect(decoded.distanciaM, 14720.0);
      expect(decoded.tieneTrazadoReal, isTrue);
      expect(decoded.puntos.length, 3);
      expect(decoded.puntos.first.latitude, closeTo(-16.53455, 0.00002));
      expect(decoded.puntos.last.longitude, closeTo(-68.19160, 0.00002));
    });

    test('compacta trazas largas preservando inicio y final', () {
      final muchos = [
        for (int i = 0; i < 1200; i++)
          LatLng(-16.53 + i * 0.00001, -68.19 + i * 0.00001),
      ];
      final compactada = TrazaVuelta.compactarPuntos(muchos, maxPuntos: 300);

      expect(compactada.length, 300);
      expect(compactada.first, muchos.first);
      expect(compactada.last, muchos.last);
    });

    test('decode tolera JSON inválido o vacío devolviendo null', () {
      expect(TrazaVuelta.decode(null), isNull);
      expect(TrazaVuelta.decode(''), isNull);
      expect(TrazaVuelta.decode('{invalido'), isNull);
    });
  });
}
