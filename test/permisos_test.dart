import 'package:continental/core/permisos.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Permisos - Directorio / Usuarios', () {
    test('Solo superadmin y admin (Secretario General) pueden ver y designar en Directorio', () {
      expect(Permisos.puedeVer('superadmin', Permisos.moduloUsuarios), isTrue);
      expect(Permisos.puedeEditar('superadmin', Permisos.moduloUsuarios), isTrue);
      expect(Permisos.puedeVer('admin', Permisos.moduloUsuarios), isTrue);
      expect(Permisos.puedeEditar('admin', Permisos.moduloUsuarios), isTrue);
    });

    test('Inspector, Hacienda (tesorero), supervisor y conductor NO pueden ver ni designar en Directorio', () {
      for (final rol in ['inspector', 'tesorero', 'supervisor', 'conductor']) {
        expect(
          Permisos.puedeVer(rol, Permisos.moduloUsuarios),
          isFalse,
          reason: '$rol no debe ver el módulo de Directorio/Usuarios',
        );
        expect(
          Permisos.puedeEditar(rol, Permisos.moduloUsuarios),
          isFalse,
          reason: '$rol no debe designar cargos en el Directorio',
        );
      }
    });
  });

  group('Permisos - Inspector (control operativo, sin gestión de cuotas ni Directorio)', () {
    test('Inspector mantiene control operativo (asistencia, vueltas, sanciones, GPS, conductores e informes) y solo lectura en cuotas', () {
      expect(Permisos.puedeVer('inspector', Permisos.moduloConductores), isTrue);
      expect(Permisos.puedeEditar('inspector', Permisos.moduloConductores), isTrue);
      expect(Permisos.puedeVer('inspector', Permisos.moduloControlEconomico), isTrue);
      expect(Permisos.puedeEditar('inspector', Permisos.moduloControlEconomico), isFalse);
      expect(Permisos.puedeVer('inspector', Permisos.moduloInformes), isTrue);
      expect(Permisos.puedeEditar('inspector', Permisos.moduloInformes), isTrue);
      expect(Permisos.puedeVer('inspector', Permisos.moduloSanciones), isTrue);
      expect(Permisos.puedeEditar('inspector', Permisos.moduloSanciones), isTrue);
      expect(Permisos.puedeVer('inspector', Permisos.moduloAsistencia), isTrue);
      expect(Permisos.puedeEditar('inspector', Permisos.moduloAsistencia), isTrue);
      expect(Permisos.puedeVer('inspector', Permisos.moduloVueltas), isTrue);
      expect(Permisos.puedeEditar('inspector', Permisos.moduloVueltas), isTrue);
      expect(Permisos.puedeVer('inspector', Permisos.moduloGps), isTrue);
      expect(Permisos.puedeVer('inspector', Permisos.moduloPerfil), isTrue);
    });

    test('Inspector NO tiene acceso a Panel Técnico ni a Directorio', () {
      expect(Permisos.puedeVer('inspector', Permisos.moduloPanelTecnico), isFalse);
      expect(Permisos.puedeEditar('inspector', Permisos.moduloPanelTecnico), isFalse);
      expect(Permisos.puedeVer('inspector', Permisos.moduloUsuarios), isFalse);
      expect(Permisos.puedeEditar('inspector', Permisos.moduloUsuarios), isFalse);
    });
  });

  group('Permisos - Conductor, Hacienda y Supervisor sin cambios inesperados', () {
    test('Conductor conserva sus permisos intactos', () {
      expect(Permisos.puedeVer('conductor', Permisos.moduloAsistencia), isTrue);
      expect(Permisos.puedeEditar('conductor', Permisos.moduloAsistencia), isTrue);
      expect(Permisos.puedeVer('conductor', Permisos.moduloControlEconomico), isTrue);
      expect(Permisos.puedeEditar('conductor', Permisos.moduloControlEconomico), isFalse);
      expect(Permisos.puedeVer('conductor', Permisos.moduloConductores), isFalse);
      expect(Permisos.puedeVer('conductor', Permisos.moduloInformes), isFalse);
    });

    test('Hacienda (tesorero) conserva control económico, conductores e informes', () {
      expect(Permisos.puedeVer('tesorero', Permisos.moduloControlEconomico), isTrue);
      expect(Permisos.puedeEditar('tesorero', Permisos.moduloControlEconomico), isTrue);
      expect(Permisos.puedeVer('tesorero', Permisos.moduloConductores), isTrue);
      expect(Permisos.puedeEditar('tesorero', Permisos.moduloConductores), isFalse);
      expect(Permisos.puedeVer('tesorero', Permisos.moduloInformes), isTrue);
      expect(Permisos.puedeEditar('tesorero', Permisos.moduloSanciones), isFalse);
    });

    test('Supervisor conserva control operativo y solo lectura económica', () {
      expect(Permisos.puedeVer('supervisor', Permisos.moduloAsistencia), isTrue);
      expect(Permisos.puedeEditar('supervisor', Permisos.moduloAsistencia), isTrue);
      expect(Permisos.puedeVer('supervisor', Permisos.moduloSanciones), isTrue);
      expect(Permisos.puedeEditar('supervisor', Permisos.moduloSanciones), isTrue);
      expect(Permisos.puedeVer('supervisor', Permisos.moduloControlEconomico), isTrue);
      expect(Permisos.puedeEditar('supervisor', Permisos.moduloControlEconomico), isFalse);
      expect(Permisos.puedeVer('supervisor', Permisos.moduloConductores), isFalse);
    });
  });
}
