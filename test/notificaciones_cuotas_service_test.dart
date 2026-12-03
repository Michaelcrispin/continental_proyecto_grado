import 'package:continental/services/notificaciones_cuotas_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('NotificacionesCuotasService - Filtro de nueva cuota por rol', () {
    test('Roles creadores de cuotas NO reciben notificación de nueva cuota', () {
      expect(
        NotificacionesCuotasService.debeRecibirNotificacionNuevaCuota(
          'superadmin',
        ),
        isFalse,
      );
      expect(
        NotificacionesCuotasService.debeRecibirNotificacionNuevaCuota('admin'),
        isFalse,
      );
      expect(
        NotificacionesCuotasService.debeRecibirNotificacionNuevaCuota(
          'tesorero',
        ),
        isFalse,
      );
      expect(
        NotificacionesCuotasService.debeRecibirNotificacionNuevaCuota(
          'hacienda',
        ),
        isFalse,
      );
      expect(
        NotificacionesCuotasService.debeRecibirNotificacionNuevaCuota(
          '  SUPERADMIN  ',
        ),
        isFalse,
      );
      expect(
        NotificacionesCuotasService.debeRecibirNotificacionNuevaCuota(
          'Tesorero',
        ),
        isFalse,
      );
    });

    test('Conductor, supervisor e inspector SÍ reciben notificación de nueva cuota', () {
      expect(
        NotificacionesCuotasService.debeRecibirNotificacionNuevaCuota(
          'conductor',
        ),
        isTrue,
      );
      expect(
        NotificacionesCuotasService.debeRecibirNotificacionNuevaCuota(
          'supervisor',
        ),
        isTrue,
      );
      expect(
        NotificacionesCuotasService.debeRecibirNotificacionNuevaCuota(
          'inspector',
        ),
        isTrue,
      );
      expect(
        NotificacionesCuotasService.debeRecibirNotificacionNuevaCuota(
          'CONDUCTOR',
        ),
        isTrue,
      );
    });
  });

  group('NotificacionesCuotasService - Vigencia y filtro de eventos pasados', () {
    final ahora = DateTime(2026, 11, 29, 22, 40);

    test('esEventoRecienteParaPopup permite hoy y bloquea días pasados', () {
      expect(
        NotificacionesCuotasService.esEventoRecienteParaPopup(
          '2026-11-29T09:15:00',
          ahora: ahora,
        ),
        isTrue,
      );
      expect(
        NotificacionesCuotasService.esEventoRecienteParaPopup(
          '2026-11-28T14:00:00',
          ahora: ahora,
        ),
        isFalse,
      );
      expect(
        NotificacionesCuotasService.esEventoRecienteParaPopup(
          '2026-10-15T10:00:00',
          ahora: ahora,
        ),
        isFalse,
      );
      expect(
        NotificacionesCuotasService.esEventoRecienteParaPopup('', ahora: ahora),
        isFalse,
      );
    });

    test('esEventoRecienteParaPopup cubre cruce de medianoche (últimas 6h)', () {
      final madrugada = DateTime(2026, 11, 30, 0, 30);
      expect(
        NotificacionesCuotasService.esEventoRecienteParaPopup(
          '2026-11-29T23:00:00',
          ahora: madrugada,
        ),
        isTrue,
      );
      expect(
        NotificacionesCuotasService.esEventoRecienteParaPopup(
          '2026-11-29T12:00:00',
          ahora: madrugada,
        ),
        isFalse,
      );
    });

    test('esDentroDeUltimosDias descarta historial antiguo de hace semanas', () {
      expect(
        NotificacionesCuotasService.esDentroDeUltimosDias(
          '2026-11-25T10:00:00',
          dias: 7,
          ahora: ahora,
        ),
        isTrue,
      );
      expect(
        NotificacionesCuotasService.esDentroDeUltimosDias(
          '2026-11-10T10:00:00',
          dias: 7,
          ahora: ahora,
        ),
        isFalse,
      );
    });

    test('esReunionVigente descarta reuniones cerradas o cuya fecha/hora ya pasó', () {
      // Reunión futura pendiente -> vigente
      expect(
        NotificacionesCuotasService.esReunionVigente(
          '2026-11-30 18:00',
          estado: 'pendiente',
          ahora: ahora,
        ),
        isTrue,
      );
      // Reunión de hoy pero más tarde -> vigente
      expect(
        NotificacionesCuotasService.esReunionVigente(
          '2026-11-29 23:30',
          estado: 'pendiente',
          ahora: ahora,
        ),
        isTrue,
      );
      // Reunión de hoy pero en hora pasada -> NO vigente
      expect(
        NotificacionesCuotasService.esReunionVigente(
          '2026-11-29 18:00',
          estado: 'pendiente',
          ahora: ahora,
        ),
        isFalse,
      );
      // Reunión de ayer -> NO vigente
      expect(
        NotificacionesCuotasService.esReunionVigente(
          '2026-11-28 19:00',
          estado: 'pendiente',
          ahora: ahora,
        ),
        isFalse,
      );
      // Reunión futura pero ya cerrada -> NO vigente
      expect(
        NotificacionesCuotasService.esReunionVigente(
          '2026-11-30 18:00',
          estado: 'cerrada',
          ahora: ahora,
        ),
        isFalse,
      );
      // Solo fecha (sin hora): hoy es vigente, ayer no
      expect(
        NotificacionesCuotasService.esReunionVigente(
          '2026-11-29',
          estado: 'pendiente',
          ahora: ahora,
        ),
        isTrue,
      );
      expect(
        NotificacionesCuotasService.esReunionVigente(
          '2026-11-28',
          estado: 'pendiente',
          ahora: ahora,
        ),
        isFalse,
      );
    });
  });
}
