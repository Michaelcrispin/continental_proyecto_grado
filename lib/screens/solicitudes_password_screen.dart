import 'package:flutter/material.dart';

import '../services/notificaciones_cuotas_service.dart';
import '../services/recuperacion_password_service.dart';
import '../services/sesion_service.dart';
import '../services/supabase_sync_service.dart';
import '../widgets/app_snackbar.dart';

const _kVerdeOscuro = Color(0xFF02634C);
const _kMintBg = Color(0xFFE8F5EF);

/// Pantalla exclusiva de "Solicitudes" (restablecimiento de contraseñas)
/// accesible únicamente para `superadmin` y `admin` (Secretario General)
/// (oculta para Inspector, Secretario de Hacienda/tesorero, supervisor y conductor).
class SolicitudesPasswordScreen extends StatefulWidget {
  const SolicitudesPasswordScreen({super.key});

  @override
  State<SolicitudesPasswordScreen> createState() =>
      _SolicitudesPasswordScreenState();
}

class _SolicitudesPasswordScreenState extends State<SolicitudesPasswordScreen> {
  List<SolicitudPasswordItem> _todas = [];
  bool _cargando = true;
  bool _verHistorial = false;
  String? _procesandoId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!RecuperacionPasswordService.puedeGestionarSolicitudes(
        SesionService.instance.rol,
      )) {
        if (mounted) {
          AppSnackBar.error(
            context,
            'Tu rol no tiene acceso al módulo de Solicitudes.',
          );
          Navigator.of(context).maybePop();
        }
        return;
      }
    });
    SupabaseSyncService.instance.cambiosRemotosNotifier.addListener(
      _onCambiosRemotos,
    );
    _cargarSolicitudes(sincronizar: true);
  }

  @override
  void dispose() {
    SupabaseSyncService.instance.cambiosRemotosNotifier.removeListener(
      _onCambiosRemotos,
    );
    super.dispose();
  }

  void _onCambiosRemotos() {
    if (mounted) _cargarSolicitudes(sincronizar: false, silencioso: true);
  }

  Future<void> _cargarSolicitudes({
    bool sincronizar = false,
    bool silencioso = false,
  }) async {
    if (!silencioso && mounted) {
      setState(() => _cargando = true);
    }
    try {
      final lista = await RecuperacionPasswordService.instance
          .listarTodasLasSolicitudes(sincronizar: sincronizar);
      if (mounted) {
        setState(() {
          _todas = lista;
          _cargando = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _cargando = false);
    }
  }

  List<SolicitudPasswordItem> get _pendientes =>
      _todas.where((s) => s.estado == 'pendiente').toList();

  List<SolicitudPasswordItem> get _historial =>
      _todas.where((s) => s.estado != 'pendiente').toList();

  String _etiquetaRol(String rol) {
    switch (rol.toLowerCase().trim()) {
      case 'superadmin':
        return 'SUPERADMIN';
      case 'inspector':
        return 'INSPECTOR';
      case 'admin':
        return 'ADMINISTRADOR';
      case 'tesorero':
        return 'SEC. DE HACIENDA';
      case 'supervisor':
        return 'SUPERVISOR';
      case 'conductor':
        return 'CONDUCTOR';
      default:
        return rol.toUpperCase();
    }
  }

  String _formatearFecha(String iso) {
    final dt = NotificacionesCuotasService.parseFechaLocal(iso);
    if (dt == null) return 'Reciente';
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final min = dt.minute.toString().padLeft(2, '0');
    return '$dd/$mm/${dt.year} · $hh:$min';
  }

  Future<void> _aprobar(SolicitudPasswordItem sol) async {
    if (_procesandoId != null) return;
    setState(() => _procesandoId = sol.idBitacora);
    try {
      await RecuperacionPasswordService.instance.aprobarSolicitud(
        sol.idBitacora,
      );
      if (!mounted) return;
      AppSnackBar.exito(
        context,
        'Solicitud aprobada para ${sol.nombre}. Ya puede crear su nueva contraseña en la app.',
      );
      await _cargarSolicitudes(sincronizar: false, silencioso: true);
    } catch (e) {
      if (!mounted) return;
      AppSnackBar.error(
        context,
        e.toString().replaceFirst('Exception: ', ''),
      );
    } finally {
      if (mounted) setState(() => _procesandoId = null);
    }
  }

  Future<void> _rechazar(SolicitudPasswordItem sol) async {
    if (_procesandoId != null) return;
    setState(() => _procesandoId = sol.idBitacora);
    try {
      await RecuperacionPasswordService.instance.rechazarSolicitud(
        sol.idBitacora,
      );
      if (!mounted) return;
      AppSnackBar.exito(
        context,
        'Solicitud de ${sol.nombre} rechazada.',
      );
      await _cargarSolicitudes(sincronizar: false, silencioso: true);
    } catch (e) {
      if (!mounted) return;
      AppSnackBar.error(
        context,
        e.toString().replaceFirst('Exception: ', ''),
      );
    } finally {
      if (mounted) setState(() => _procesandoId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final topPadding = MediaQuery.of(context).padding.top;
    final listaVisible = _verHistorial ? _historial : _pendientes;

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      body: Column(
        children: [
          // 1. Encabezado verde corporativo
          Container(
            width: double.infinity,
            decoration: const BoxDecoration(
              color: _kVerdeOscuro,
              borderRadius: BorderRadius.vertical(
                bottom: Radius.circular(32),
              ),
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, topPadding + 8, 16, 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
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
                      IconButton(
                        icon: const Icon(
                          Icons.refresh_rounded,
                          color: Colors.white,
                          size: 22,
                        ),
                        tooltip: 'Actualizar solicitudes',
                        onPressed: () => _cargarSolicitudes(sincronizar: true),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: const Icon(
                          Icons.lock_reset_rounded,
                          color: Colors.white,
                          size: 26,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Solicitudes (${_pendientes.length})',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 23,
                                fontWeight: FontWeight.w900,
                                letterSpacing: -0.3,
                              ),
                            ),
                            const SizedBox(height: 2),
                            const Text(
                              'Autorización de restablecimiento de contraseñas',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 12.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          // 2. Selector Pendientes / Historial
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: _buildTabBoton(
                    titulo: 'Pendientes (${_pendientes.length})',
                    seleccionado: !_verHistorial,
                    onTap: () => setState(() => _verHistorial = false),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _buildTabBoton(
                    titulo: 'Historial (${_historial.length})',
                    seleccionado: _verHistorial,
                    onTap: () => setState(() => _verHistorial = true),
                  ),
                ),
              ],
            ),
          ),

          // 3. Lista de solicitudes
          Expanded(
            child: _cargando
                ? const Center(
                    child: CircularProgressIndicator(color: _kVerdeOscuro),
                  )
                : listaVisible.isEmpty
                    ? _buildEstadoVacio()
                    : RefreshIndicator(
                        color: _kVerdeOscuro,
                        onRefresh: () => _cargarSolicitudes(sincronizar: true),
                        child: ListView.separated(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                          itemCount: listaVisible.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 12),
                          itemBuilder: (_, idx) =>
                              _buildTarjetaSolicitud(listaVisible[idx]),
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabBoton({
    required String titulo,
    required bool seleccionado,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(vertical: 11),
        decoration: BoxDecoration(
          color: seleccionado ? _kVerdeOscuro : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: seleccionado ? _kVerdeOscuro : const Color(0xFFE2E8F0),
          ),
        ),
        alignment: Alignment.center,
        child: Text(
          titulo,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w800,
            color: seleccionado ? Colors.white : const Color(0xFF475569),
          ),
        ),
      ),
    );
  }

  Widget _buildEstadoVacio() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(18),
              decoration: const BoxDecoration(
                color: _kMintBg,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.mark_email_read_rounded,
                color: _kVerdeOscuro,
                size: 38,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              _verHistorial
                  ? 'Aún no hay historial de solicitudes'
                  : 'No hay solicitudes pendientes',
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: Color(0xFF0F172A),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _verHistorial
                  ? 'Aquí verás las solicitudes aprobadas, completadas o rechazadas.'
                  : 'Cuando un usuario solicite cambiar su contraseña desde el inicio de sesión, aparecerá aquí para que puedas autorizarlo.',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                color: Color(0xFF64748B),
                height: 1.4,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTarjetaSolicitud(SolicitudPasswordItem sol) {
    final esPendiente = sol.estado == 'pendiente';
    final ocupado = _procesandoId == sol.idBitacora;

    Color badgeBg = _kMintBg;
    Color badgeColor = _kVerdeOscuro;
    String textoEstado = 'Pendiente';

    if (sol.estado == 'aprobada') {
      badgeBg = const Color(0xFFECFDF5);
      badgeColor = const Color(0xFF059669);
      textoEstado = 'Aprobada · ${sol.minutosRestantes()} min';
    } else if (sol.estado == 'completada') {
      badgeBg = _kMintBg;
      badgeColor = _kVerdeOscuro;
      textoEstado = 'Completada';
    } else if (sol.estado == 'rechazada') {
      badgeBg = const Color(0xFFFEE2E2);
      badgeColor = const Color(0xFFDC2626);
      textoEstado = 'Rechazada';
    } else if (sol.estado == 'expirada') {
      badgeBg = const Color(0xFFF1F5F9);
      badgeColor = const Color(0xFF64748B);
      textoEstado = 'Vencida';
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: esPendiente
              ? const Color(0xFFA8E6C8)
              : const Color(0xFFE2E8F0),
          width: esPendiente ? 1.4 : 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: _kMintBg,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.person_rounded,
                  color: _kVerdeOscuro,
                  size: 24,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      sol.nombre,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${sol.etiquetaIdentificador} · ${_etiquetaRol(sol.rol)}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF64748B),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: badgeBg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  textoEstado,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: badgeColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              const Icon(
                Icons.schedule_rounded,
                size: 15,
                color: Color(0xFF94A3B8),
              ),
              const SizedBox(width: 5),
              Text(
                'Solicitado: ${_formatearFecha(sol.createdAt)}',
                style: const TextStyle(
                  fontSize: 12,
                  color: Color(0xFF64748B),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          if (sol.aprobadoPor != null && sol.aprobadoPor!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Autorizado por: ${sol.aprobadoPor}',
              style: const TextStyle(
                fontSize: 12,
                color: Color(0xFF065F46),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (esPendiente) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: ocupado ? null : () => _rechazar(sol),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFFDC2626),
                      side: const BorderSide(color: Color(0xFFFCA5A5)),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(Icons.close_rounded, size: 18),
                    label: const Text(
                      'Rechazar',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: ocupado ? null : () => _aprobar(sol),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _kVerdeOscuro,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: ocupado
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 2,
                            ),
                          )
                        : const Icon(Icons.check_rounded, size: 18),
                    label: const Text(
                      'Aprobar',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
