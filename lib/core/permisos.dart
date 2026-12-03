import 'package:flutter/material.dart';
import '../widgets/app_snackbar.dart';

/// Helper centralizado de control de acceso basado en roles (RBAC).
///
/// Roles reconocidos en el sistema:
/// - 'superadmin' (oculto en Directorio, control total del sistema)
/// - 'inspector' (control operativo: asistencia, vueltas, sanciones, GPS, conductores e informes; SIN gestionar cuotas ni Directorio)
/// - 'admin' (Secretario General: puede designar en Directorio y administrar el sindicato)
/// - 'supervisor' (control operativo: asistencia, vueltas, sanciones, GPS y lectura de cuotas)
/// - 'tesorero' (Secretario de Hacienda: gestión económica completa)
/// - 'conductor' (operación diaria de socio chofer)
class Permisos {
  // Constantes de identificación de módulos
  static const String moduloPanelTecnico = 'panel_tecnico';
  static const String moduloUsuarios = 'usuarios';
  static const String moduloConductores = 'conductores';
  static const String moduloSanciones = 'sanciones';
  static const String moduloControlEconomico = 'control_economico';
  static const String moduloAsistencia = 'asistencia';
  static const String moduloVueltas = 'vueltas';
  static const String moduloInformes = 'informes';
  static const String moduloGps = 'gps';
  static const String moduloPerfil = 'perfil';

  // Helper interno: superadmin e inspector comparten acceso operativo (conductores,
  // informes, asistencia, vueltas, sanciones); las cuotas son solo para Hacienda/Admin/Superadmin.
  static bool _esOperativoTotal(String r) =>
      r == 'superadmin' || r == 'inspector';

  /// Determina si un [rol] tiene permiso para VISUALIZAR un [modulo].
  ///
  /// Reglas de negocio:
  /// - superadmin: Todo, incluyendo 'panel_tecnico' y 'usuarios' (Directorio).
  /// - admin (Secretario General): Usuarios (Directorio), conductores, sanciones, económico, asistencia, vueltas, informes, gps, perfil.
  /// - inspector: Asistencia, vueltas, sanciones, gps, conductores, informes, perfil y cuotas solo lectura (SIN gestionar cuotas, SIN 'usuarios'/Directorio ni 'panel_tecnico').
  /// - supervisor: Asistencia, vueltas, sanciones, cuotas (solo lectura), gps, perfil (SIN 'usuarios', conductores ni informes).
  /// - tesorero (Secretario de Hacienda): Gestión económica completa, conductores, informes y vista de conductor en módulos operativos (SIN 'usuarios').
  /// - conductor: Asistencia, vueltas, sanciones, cuotas (propias), gps, perfil (SIN 'usuarios', conductores, informes ni panel técnico).
  static bool puedeVer(String? rol, String modulo) {
    if (rol == null) return false;
    final r = rol.toLowerCase().trim();

    switch (modulo) {
      case moduloPanelTecnico:
        return r == 'superadmin';

      case moduloUsuarios:
        // Solo Superadmin y Secretario General (admin) pueden ver y gestionar el Directorio.
        return r == 'superadmin' || r == 'admin';

      case moduloConductores:
        return _esOperativoTotal(r) || r == 'admin' || r == 'tesorero';

      case moduloControlEconomico:
        // Conductor ve sus cuotas; tesorero/admin/superadmin gestionan caja; supervisor e inspector solo lectura.
        return _esOperativoTotal(r) || r == 'admin' || r == 'conductor' || r == 'supervisor' || r == 'tesorero';

      case moduloInformes:
        return _esOperativoTotal(r) || r == 'admin' || r == 'tesorero';

      case moduloAsistencia:
      case moduloVueltas:
      case moduloSanciones:
      case moduloGps:
      case moduloPerfil:
        return true;

      default:
        return false;
    }
  }

  /// Determina si un [rol] tiene autorización para CREAR / EDITAR / GESTIONAR en un [modulo].
  static bool puedeEditar(String? rol, String modulo) {
    if (rol == null) return false;
    final r = rol.toLowerCase().trim();

    switch (modulo) {
      case moduloPanelTecnico:
        return r == 'superadmin';

      case moduloUsuarios:
        // Solo Superadmin y Secretario General (admin) pueden designar/editar cargos en el Directorio.
        return r == 'superadmin' || r == 'admin';

      case moduloConductores:
        return _esOperativoTotal(r) || r == 'admin';

      case moduloControlEconomico:
        // Solo Secretario de Hacienda (tesorero), Secretario General (admin) y Superadmin gestionan cuotas/caja.
        return r == 'superadmin' || r == 'admin' || r == 'tesorero';

      case moduloInformes:
        return _esOperativoTotal(r) || r == 'admin';

      case moduloSanciones:
        // Supervisor e inspector controlan sanciones; admin y superadmin gestión completa.
        return _esOperativoTotal(r) || r == 'admin' || r == 'supervisor';

      case moduloAsistencia:
      case moduloVueltas:
        // Supervisor, inspector, admin y superadmin registran vueltas y asistencia.
        // El conductor solo puede marcar su propia asistencia.
        if (modulo == moduloAsistencia && r == 'conductor') return true;
        return _esOperativoTotal(r) || r == 'admin' || r == 'supervisor';

      case moduloPerfil:
        return true;

      default:
        return false;
    }
  }

  /// Protege una pantalla verificando que el rol tenga permiso de entrada.
  /// Si no tiene permiso, muestra un mensaje de advertencia y saca al usuario de la pantalla.
  static bool verificarAcceso(BuildContext context, String? rol, String modulo) {
    if (!puedeVer(rol, modulo)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          AppSnackBar.error(
            context,
            'Acceso restringido: El rol "$rol" no tiene permiso para este módulo.',
          );
          Navigator.of(context).maybePop();
        }
      });
      return false;
    }
    return true;
  }
}
