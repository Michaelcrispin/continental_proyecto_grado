import 'dart:convert';

import 'package:continental/services/recuperacion_password_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RecuperacionPasswordService - Permisos por rol', () {
    test('Solo superadmin y admin (Secretario General) reciben y gestionan solicitudes', () {
      expect(
        RecuperacionPasswordService.puedeGestionarSolicitudes('superadmin'),
        isTrue,
      );
      expect(
        RecuperacionPasswordService.puedeGestionarSolicitudes('admin'),
        isTrue,
      );
      expect(
        RecuperacionPasswordService.puedeGestionarSolicitudes('  ADMIN  '),
        isTrue,
      );
    });

    test('Inspector, Hacienda (tesorero), supervisor y conductor NO reciben solicitudes', () {
      expect(
        RecuperacionPasswordService.puedeGestionarSolicitudes('inspector'),
        isFalse,
      );
      expect(
        RecuperacionPasswordService.puedeGestionarSolicitudes('tesorero'),
        isFalse,
      );
      expect(
        RecuperacionPasswordService.puedeGestionarSolicitudes('hacienda'),
        isFalse,
      );
      expect(
        RecuperacionPasswordService.puedeGestionarSolicitudes('supervisor'),
        isFalse,
      );
      expect(
        RecuperacionPasswordService.puedeGestionarSolicitudes('conductor'),
        isFalse,
      );
      expect(
        RecuperacionPasswordService.puedeGestionarSolicitudes(null),
        isFalse,
      );
      expect(
        RecuperacionPasswordService.puedeGestionarSolicitudes(''),
        isFalse,
      );
    });
  });

  group('RecuperacionPasswordService - Estados y vigencia de aprobación', () {
    final ahora = DateTime(2026, 11, 30, 15, 50);

    test('Solicitud pendiente se parsea correctamente', () {
      final item = RecuperacionPasswordService.fromBitacoraRow(
        {
          'id_bitacora': 'bit-1',
          'accion': RecuperacionPasswordService.accionPendiente,
          'tabla': 'usuario',
          'id_registro': 'usu-1',
          'detalles': jsonEncode({
            'nombre': 'Juan Carlos Quispe',
            'rol': 'conductor',
            'ci': '6849201',
            'gmail': 'juan.quispe@email.com',
          }),
          'created_at': '2026-11-30T15:48:00',
          'updated_at': '2026-11-30T15:48:00',
        },
        ahora: ahora,
      );
      expect(item, isNotNull);
      expect(item!.estado, 'pendiente');
      expect(item.estaAprobadaVigente(ahora: ahora), isFalse);
      expect(item.etiquetaIdentificador, 'CI 6849201');
    });

    test('Solicitud aprobada dentro de 30 min está vigente', () {
      final item = RecuperacionPasswordService.fromBitacoraRow(
        {
          'id_bitacora': 'bit-2',
          'accion': RecuperacionPasswordService.accionAprobada,
          'tabla': 'usuario',
          'id_registro': 'usu-1',
          'detalles': jsonEncode({
            'nombre': 'Juan Carlos Quispe',
            'rol': 'conductor',
            'ci': '6849201',
            'aprobado_por': 'Super Administrador',
            'aprobado_en': '2026-11-30T15:45:00',
            'expira_en': '2026-11-30T16:15:00',
          }),
          'created_at': '2026-11-30T15:40:00',
          'updated_at': '2026-11-30T15:45:00',
        },
        ahora: ahora,
      );
      expect(item, isNotNull);
      expect(item!.estado, 'aprobada');
      expect(item.estaAprobadaVigente(ahora: ahora), isTrue);
      expect(item.minutosRestantes(ahora: ahora), greaterThan(20));
    });

    test('Solicitud aprobada vencida cambia a expirada', () {
      final item = RecuperacionPasswordService.fromBitacoraRow(
        {
          'id_bitacora': 'bit-3',
          'accion': RecuperacionPasswordService.accionAprobada,
          'tabla': 'usuario',
          'id_registro': 'usu-1',
          'detalles': jsonEncode({
            'nombre': 'Juan Carlos Quispe',
            'rol': 'conductor',
            'ci': '6849201',
            'aprobado_por': 'Super Administrador',
            'aprobado_en': '2026-11-30T14:00:00',
            'expira_en': '2026-11-30T14:30:00',
          }),
          'created_at': '2026-11-30T13:55:00',
          'updated_at': '2026-11-30T14:00:00',
        },
        ahora: ahora,
      );
      expect(item, isNotNull);
      expect(item!.estado, 'expirada');
      expect(item.estaAprobadaVigente(ahora: ahora), isFalse);
      expect(item.minutosRestantes(ahora: ahora), 0);
    });

    test('Solicitud rechazada y completada no permiten cambio de contraseña', () {
      final rechazada = RecuperacionPasswordService.fromBitacoraRow(
        {
          'id_bitacora': 'bit-4',
          'accion': RecuperacionPasswordService.accionRechazada,
          'tabla': 'usuario',
          'id_registro': 'usu-1',
          'detalles': jsonEncode({'nombre': 'Test', 'gmail': 't@t.com'}),
          'created_at': '2026-11-30T15:40:00',
          'updated_at': '2026-11-30T15:45:00',
        },
        ahora: ahora,
      );
      final completada = RecuperacionPasswordService.fromBitacoraRow(
        {
          'id_bitacora': 'bit-5',
          'accion': RecuperacionPasswordService.accionCompletada,
          'tabla': 'usuario',
          'id_registro': 'usu-1',
          'detalles': jsonEncode({'nombre': 'Test', 'gmail': 't@t.com'}),
          'created_at': '2026-11-30T15:40:00',
          'updated_at': '2026-11-30T15:48:00',
        },
        ahora: ahora,
      );
      expect(rechazada!.estado, 'rechazada');
      expect(rechazada.estaAprobadaVigente(ahora: ahora), isFalse);
      expect(completada!.estado, 'completada');
      expect(completada.estaAprobadaVigente(ahora: ahora), isFalse);
    });
  });
}
