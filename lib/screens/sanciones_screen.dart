import 'package:flutter/material.dart';

import '../core/permisos.dart';
import '../domain/reglas_asistencia.dart';
import '../domain/ruta_continental.dart';
import '../services/database_helper.dart';
import '../services/sesion_service.dart';
import '../services/supabase_sync_service.dart';
import '../services/ubicacion_vivo_service.dart';
import '../widgets/avatar_conductor.dart';
import '../widgets/informe_sanciones_whatsapp_dialog.dart';
import '../widgets/vuelta_castigo_sheet.dart';
import 'cuotas/widgets/dialogo_informe_whatsapp.dart';

import '../widgets/app_bottom_bar.dart';
import '../widgets/app_snackbar.dart';
import 'asistencia/asistencia_screen.dart';
import 'cuotas/cuotas_screen.dart';
import 'gps/ruta_oficial_screen.dart';
import 'home_screen.dart';

// ---------- Paleta Corporativa Sindicato Continental ----------
const _kVerdeContinental = Color(0xFF02634C);
const _kVerdeClaro = Color(0xFFE6F4F0);
const _kVerdeActivo = Color(0xFF10B981);
const _kAmbar = Color(0xFFD97706);
const _kRojo = Color(0xFFEF4444);
const _kSlate = Color(0xFF64748B);
const _kTexto = Color(0xFF0F172A);
const _kFondo = Color(0xFFF8FAFC);
const _kBorde = Color(0xFFE2E8F0);

/// Control de Sanciones Automáticas por Tardanza (HU05 | RF11-RF12).
///
/// Todo se alimenta de SQLite:
/// - `sancion` + `conductor` + `asistencia` + `punto_de_control` + `automovil`.
/// - El rol `conductor` solo ve sus propias sanciones.
/// - Admin / superadmin / supervisor pueden registrar vueltas de castigo.
/// - Al completar las vueltas asignadas la sanción se cierra automáticamente.
class SancionesScreen extends StatefulWidget {
  const SancionesScreen({super.key});

  @override
  State<SancionesScreen> createState() => _SancionesScreenState();
}

class _SancionesScreenState extends State<SancionesScreen> {
  List<Map<String, dynamic>> _sanciones = [];
  List<Map<String, dynamic>> _ausentes = [];
  Map<String, dynamic>? _miAsistenciaDia;
  String _filtro = 'todas'; // 'todas' | 'pendientes' | 'cumplidas'
  // Fecha activa en Control de Sanciones: inicia siempre en HOY para que cada día
  // muestre únicamente sus propias sanciones sin mezclar días anteriores.
  DateTime _fechaSeleccionada = DateTime.now();
  String? _horaLimite;
  String? _error;
  bool _cargando = true;
  bool _puedeEditar = false;
  bool _registrando = false;

  @override
  void initState() {
    super.initState();
    _puedeEditar = Permisos.puedeEditar(
      SesionService.instance.rol,
      Permisos.moduloSanciones,
    );
    SupabaseSyncService.instance.cambiosRemotosNotifier.addListener(
      _onCambiosRemotos,
    );
    UbicacionVivoService.instance.vueltasActualizadasNotifier.addListener(
      _onCambiosRemotos,
    );
    _cargar();
    // Traer actualizaciones recientes de Supabase sin bloquear la carga inicial
    SupabaseSyncService.instance
        .sincronizarAhora(forzarPull: true)
        .then((_) {
      if (mounted) _cargar(silencioso: true);
    }).catchError((_) {});
  }

  @override
  void dispose() {
    SupabaseSyncService.instance.cambiosRemotosNotifier.removeListener(
      _onCambiosRemotos,
    );
    UbicacionVivoService.instance.vueltasActualizadasNotifier.removeListener(
      _onCambiosRemotos,
    );
    super.dispose();
  }

  void _onCambiosRemotos() {
    if (mounted) _cargar(silencioso: true);
  }

  String get _fechaSeleccionadaIso {
    final y = _fechaSeleccionada.year.toString().padLeft(4, '0');
    final m = _fechaSeleccionada.month.toString().padLeft(2, '0');
    final d = _fechaSeleccionada.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  bool get _esHoy {
    final ahora = DateTime.now();
    return _fechaSeleccionada.year == ahora.year &&
        _fechaSeleccionada.month == ahora.month &&
        _fechaSeleccionada.day == ahora.day;
  }

  String _etiquetaFechaSeleccionada() {
    const meses = [
      'Ene',
      'Feb',
      'Mar',
      'Abr',
      'May',
      'Jun',
      'Jul',
      'Ago',
      'Sep',
      'Oct',
      'Nov',
      'Dic',
    ];
    final d = _fechaSeleccionada.day.toString().padLeft(2, '0');
    final mes = meses[_fechaSeleccionada.month - 1];
    final y = _fechaSeleccionada.year;
    return _esHoy ? 'Hoy, $d $mes $y' : '$d $mes $y';
  }

  void _cambiarDia(int delta) {
    final nueva = _fechaSeleccionada.add(Duration(days: delta));
    final ahora = DateTime.now();
    final hoySoloDia = DateTime(ahora.year, ahora.month, ahora.day);
    final nuevaSoloDia = DateTime(nueva.year, nueva.month, nueva.day);
    if (nuevaSoloDia.isAfter(hoySoloDia)) return;
    setState(() => _fechaSeleccionada = nuevaSoloDia);
    _cargar();
  }

  Future<void> _elegirFechaCalendario() async {
    final ahora = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _fechaSeleccionada,
      firstDate: DateTime(2024, 1, 1),
      lastDate: DateTime(ahora.year, ahora.month, ahora.day),
      builder: (ctx, child) => Theme(
        data: Theme.of(ctx).copyWith(
          colorScheme: const ColorScheme.light(
            primary: _kVerdeContinental,
            onPrimary: Colors.white,
            onSurface: _kTexto,
          ),
        ),
        child: child ?? const SizedBox(),
      ),
    );
    if (picked != null) {
      setState(() => _fechaSeleccionada = picked);
      _cargar();
    }
  }

  // ---------------------------------------------------------------------------
  // Datos
  // ---------------------------------------------------------------------------
  Future<void> _cargar({bool silencioso = false}) async {
    if (mounted && !silencioso) {
      setState(() {
        _cargando = true;
        _error = null;
      });
    }

    try {
      final sesion = SesionService.instance;
      // Conductor y Secretario de Hacienda (tesorero) ven únicamente sus propias sanciones
      final esVistaConductor = sesion.usaVistaConductorOperativa;
      final idPropio = esVistaConductor ? sesion.idConductor : null;

      if (esVistaConductor && (idPropio == null || idPropio.isEmpty)) {
        if (!mounted) return;
        setState(() {
          _sanciones = [];
          _miAsistenciaDia = null;
          _horaLimite = null;
          _cargando = false;
        });
        return;
      }

      await DatabaseHelper.instance.sincronizarHorariosSanciones();
      // Solo cargamos las sanciones correspondientes a la fecha seleccionada (por defecto HOY)
      final lista = await DatabaseHelper.instance.sancionesDetalle(
        idConductor: idPropio,
        fecha: _fechaSeleccionadaIso,
      );
      final horario = await DatabaseHelper.instance.obtenerHorarioActivo();

      // En vista conductor, consultar también su asistencia de la fecha seleccionada
      // para mostrar si llegó puntual, tarde o no asistió cuando no haya sanciones.
      Map<String, dynamic>? miAsistenciaDia;
      if (esVistaConductor && idPropio != null && idPropio.isNotEmpty) {
        try {
          final misAsist = await DatabaseHelper.instance.asistenciasDetalle(
            idConductor: idPropio,
            fecha: _fechaSeleccionadaIso,
          );
          if (misAsist.isNotEmpty) {
            miAsistenciaDia = misAsist.first;
          }
        } catch (_) {}
      }

      // Calcular conductores activos que NO vinieron en la fecha seleccionada (para informe WhatsApp)
      List<Map<String, dynamic>> ausentesDia = const [];
      if (!esVistaConductor) {
        try {
          final todos = await DatabaseHelper.instance.conductoresConAuto();
          final asistenciasDia = await DatabaseHelper.instance
              .asistenciasDetalle(fecha: _fechaSeleccionadaIso);
          final idsAsistieron = <String>{};
          for (final a in asistenciasDia) {
            final est = a['estado']?.toString().toLowerCase() ?? '';
            final idC = a['id_conductor']?.toString() ?? '';
            if (idC.isNotEmpty && est != 'falta') {
              idsAsistieron.add(idC);
            }
          }
          for (final s in lista) {
            final idC = s['id_conductor']?.toString() ?? '';
            if (idC.isNotEmpty) idsAsistieron.add(idC);
          }
          ausentesDia = todos.where((c) {
            final idC = c['id_conductor']?.toString() ?? '';
            return idC.isNotEmpty && !idsAsistieron.contains(idC);
          }).toList()
            ..sort(
              (a, b) => (a['nombre']?.toString() ?? '')
                  .compareTo(b['nombre']?.toString() ?? ''),
            );
        } catch (_) {}
      }

      if (!mounted) return;
      setState(() {
        _sanciones = lista;
        _ausentes = ausentesDia;
        _miAsistenciaDia = miAsistenciaDia;
        _horaLimite = horario == null ? null : _formatearLimite(horario);
        _cargando = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cargando = false;
        _error = 'No se pudieron cargar las sanciones.\n$e';
      });
    }
  }

  String _formatearLimite(Map<String, dynamic> horario) {
    final entrada = horario['hora_entrada']?.toString() ?? '07:30';
    final tolerancia = (horario['tolerancia_min'] as num?)?.toInt() ?? 30;
    final partes = entrada.split(':');
    final hora = int.tryParse(partes.first) ?? 7;
    final minuto = int.tryParse(partes.length > 1 ? partes[1] : '0') ?? 0;
    final total = (hora * 60 + minuto + tolerancia) % (24 * 60);
    final hh = total ~/ 60;
    final mm = total % 60;
    final sufijo = hh >= 12 ? 'PM' : 'AM';
    final h12 = hh % 12 == 0 ? 12 : hh % 12;
    return '${h12.toString().padLeft(2, '0')}:${mm.toString().padLeft(2, '0')} $sufijo';
  }

  bool _esCumplida(Map<String, dynamic> s) {
    if (s['estado']?.toString().toLowerCase() == 'cumplida') return true;
    final asignadas = (s['vueltas_asignadas'] as num?)?.toInt() ?? 0;
    final cumplidas = (s['vueltas_cumplidas'] as num?)?.toInt() ?? 0;
    return asignadas > 0 && cumplidas >= asignadas;
  }

  List<Map<String, dynamic>> get _filtradas {
    switch (_filtro) {
      case 'pendientes':
        return _sanciones.where((s) => !_esCumplida(s)).toList();
      case 'cumplidas':
        return _sanciones.where(_esCumplida).toList();
      default:
        final lista = List<Map<String, dynamic>>.from(_sanciones);
        lista.sort((a, b) {
          final aCumplida = _esCumplida(a);
          final bCumplida = _esCumplida(b);
          if (aCumplida != bCumplida) {
            return aCumplida ? 1 : -1;
          }
          return 0;
        });
        return lista;
    }
  }

  int get _cumplidas => _sanciones.where(_esCumplida).length;
  int get _pendientes => _sanciones.length - _cumplidas;

  Future<void> _refrescarConNube() async {
    try {
      await SupabaseSyncService.instance.sincronizarAhora(forzarPull: true);
    } catch (_) {}
    await _cargar(silencioso: _sanciones.isNotEmpty);
  }

  Future<void> _registrarVuelta(Map<String, dynamic> sancion) async {
    if (_registrando || !_puedeEditar) return;

    final asignadas = (sancion['vueltas_asignadas'] as num?)?.toInt() ?? 0;
    final cumplidas = (sancion['vueltas_cumplidas'] as num?)?.toInt() ?? 0;
    final nombre = sancion['conductor_nombre']?.toString() ?? 'el conductor';
    final faltan = asignadas - cumplidas;

    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: const Row(
          children: [
            Icon(Icons.gavel_rounded, color: _kVerdeContinental),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Registrar vuelta de castigo',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
              ),
            ),
          ],
        ),
        content: Text(
          '¿Confirmas que $nombre completó 1 vuelta de sanción?\n\n'
          'Progreso actual: $cumplidas de $asignadas. '
          '${faltan <= 1 ? 'Esta vuelta cerraría la sanción.' : 'Quedarían ${faltan - 1} pendientes.'}',
          style: const TextStyle(color: _kSlate, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              'Cancelar',
              style: TextStyle(color: _kSlate, fontWeight: FontWeight.w600),
            ),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('Sí, registrar'),
            style: ElevatedButton.styleFrom(
              backgroundColor: _kVerdeContinental,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ],
      ),
    );

    if (confirmar != true) return;

    setState(() => _registrando = true);
    try {
      final actualizada = await DatabaseHelper.instance.registrarVueltaSancion(
        sancion['id_sancion'].toString(),
      );
      // Recargar en modo silencioso para NO destruir la lista ni saltar al inicio del scroll
      await _cargar(silencioso: true);
      if (!mounted) return;

      final cerrada = actualizada['estado']?.toString() == 'cumplida';
      AppSnackBar.mostrar(
        context,
        mensaje: cerrada
            ? 'Sanción cerrada: $nombre completó las $asignadas vueltas.'
            : 'Vuelta registrada para $nombre.',
        tipo: cerrada ? AppSnackBarTipo.exito : AppSnackBarTipo.neutro,
      );
    } catch (e) {
      if (!mounted) return;
      AppSnackBar.error(context, 'No se pudo registrar la vuelta: $e');
    } finally {
      if (mounted) setState(() => _registrando = false);
    }
  }

  Future<void> _abrirMapaVueltasGps(Map<String, dynamic> sancion) async {
    final idCond = sancion['id_conductor']?.toString() ?? '';
    final fechaRaw = (sancion['fecha']?.toString().trim().isNotEmpty == true)
        ? sancion['fecha'].toString().trim()
        : _fechaSeleccionadaIso;
    final fechaSancion =
        fechaRaw.length >= 10 ? fechaRaw.substring(0, 10) : _fechaSeleccionadaIso;
    List<String> horasCierre = const [];

    if (idCond.isNotEmpty) {
      try {
        final db = await DatabaseHelper.instance.database;
        final filasCierre = await db.rawQuery('''
          SELECT hora, tipo
          FROM vueltas
          WHERE id_conductor = ?
            AND SUBSTR(COALESCE(NULLIF(TRIM(fecha), ''), created_at), 1, 10) = ?
          ORDER BY created_at ASC, hora ASC
        ''', [idCond, fechaSancion]);
        horasCierre = filasCierre
            .where((f) {
              final tipo = f['tipo']?.toString().toLowerCase() ?? '';
              final h = f['hora']?.toString() ?? '';
              return tipo == 'sancion' ||
                  (h.isNotEmpty &&
                      ReglasAsistencia.esHoraCastigo(
                        horaActual: h,
                        horaInicioCastigo: '21:00',
                      ));
            })
            .map((f) => f['hora']?.toString() ?? '')
            .where((h) => h.isNotEmpty)
            .toList();
      } catch (_) {}
    }

    if (!mounted) return;
    final datos = <String, dynamic>{
      ...sancion,
      'conductor':
          (sancion['conductor_nombre'] ?? sancion['conductor'] ?? 'Conductor')
              .toString(),
      'unidad': (sancion['numero_interno'] ?? '-').toString(),
      'placa': (sancion['placa'] ?? 'S/P').toString(),
      'foto': sancion['conductor_foto']?.toString(),
      'vueltas_hechas': (sancion['vueltas_cumplidas'] as num?)?.toInt() ?? 0,
      'vueltas_meta': (sancion['vueltas_asignadas'] as num?)?.toInt() ?? 2,
      'horas_cierre': horasCierre,
    };

    await VueltaCastigoSheet.mostrar(context, datos);
    if (mounted) await _cargar(silencioso: true);
  }

  // ---------------------------------------------------------------------------
  // Interfaz
  // ---------------------------------------------------------------------------
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBody: true,
      backgroundColor: _kFondo,
      bottomNavigationBar: AppBottomBar(
        currentTab: AppBottomTab.sanciones,
        onTabSelected: (tab) {
          if (tab == AppBottomTab.sanciones) {
            _cargar();
          } else if (tab == AppBottomTab.inicio) {
            if (Navigator.canPop(context)) {
              Navigator.pop(context);
            } else {
              Navigator.pushReplacement(
                context,
                MaterialPageRoute(builder: (_) => const HomeScreen()),
              );
            }
          } else if (tab == AppBottomTab.asistencias) {
            Navigator.pushReplacement(
              context,
              MaterialPageRoute(builder: (_) => const AsistenciaScreen()),
            );
          } else if (tab == AppBottomTab.cuotas) {
            Navigator.pushReplacement(
              context,
              MaterialPageRoute(builder: (_) => const CuotasScreen()),
            );
          }
        },
      ),
      body: RefreshIndicator(
        onRefresh: _refrescarConNube,
        color: _kVerdeContinental,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(
            parent: ClampingScrollPhysics(),
          ),
          padding: EdgeInsets.zero,
          children: [
            _encabezado(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 124),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Selector diario de fecha (inicia en HOY; permite consultar días anteriores sin perder historial)
                  _selectorFechaDia(),
                  if (_esPuenteBolivia && _sanciones.isEmpty && !_cargando) ...[
                    const SizedBox(height: 14),
                    _estadoPuenteBolivia(),
                    const SizedBox(height: 12),
                    _tarjetaCircuitoCastigo(),
                  ] else ...[
                    // Solo directiva operativa (Superadmin, Inspector, Admin, Supervisor) ve el dashboard de KPIs
                    if (!SesionService.instance.usaVistaConductorOperativa) ...[
                      const SizedBox(height: 12),
                      _kpis(),
                    ],
                    const SizedBox(height: 12),
                    // Acceso directo al circuito oficial de vueltas de castigo (unificado desde Vueltas)
                    _tarjetaCircuitoCastigo(),
                    // Solo directiva operativa (Superadmin, Admin, Supervisor) ve el informe masivo WhatsApp
                    if (!SesionService.instance.usaVistaConductorOperativa) ...[
                      const SizedBox(height: 12),
                      _botonWhatsappDirectiva(),
                    ],
                    const SizedBox(height: 14),
                    _filtros(),
                    const SizedBox(height: 14),
                    _contenido(),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Acceso directo a la ruta oficial del circuito de castigo (14.69 km).
  Widget _tarjetaCircuitoCastigo() {
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () {
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const RutaOficialScreen()),
        );
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: _kBorde),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.03),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: _kVerdeClaro,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                Icons.alt_route_rounded,
                color: _kVerdeContinental,
                size: 22,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Circuito de vueltas de castigo',
                    style: TextStyle(
                      color: _kTexto,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Villadela ⇄ Teleférico Amarillo (${RutaContinental.distanciaCircuitoKm.toStringAsFixed(2)} km)',
                    style: const TextStyle(
                      color: _kSlate,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.chevron_right_rounded,
              color: _kVerdeContinental,
              size: 22,
            ),
          ],
        ),
      ),
    );
  }

  Widget _encabezado() {
    final topPadding = MediaQuery.of(context).padding.top;
    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        color: _kVerdeContinental,
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(30)),
        boxShadow: [
          BoxShadow(
            color: Color(0x3302634C),
            blurRadius: 16,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, topPadding + 8, 16, 20),
        child: Row(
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
              onPressed: () {
                if (Navigator.canPop(context)) {
                  Navigator.pop(context);
                } else {
                  Navigator.pushReplacement(
                    context,
                    MaterialPageRoute(builder: (_) => const HomeScreen()),
                  );
                }
              },
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Control de Sanciones',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.2,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      const Icon(
                        Icons.schedule_rounded,
                        size: 13,
                        color: Color(0xFFE6F4F0),
                      ),
                      const SizedBox(width: 3),
                      Flexible(
                        child: Text(
                          _horaLimite == null
                              ? 'Llegadas > 08:00 AM generan +2 vueltas'
                              : 'Llegadas > $_horaLimite generan +2 vueltas',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.88),
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            GestureDetector(
              onTap: _cargando ? null : _refrescarConNube,
              child: Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.refresh_rounded,
                  color: _kVerdeContinental,
                  size: 22,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Selector compacto de fecha diaria para consultar sanciones de hoy o días pasados.
  Widget _selectorFechaDia() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _kBorde),
      ),
      child: Row(
        children: [
          IconButton(
            onPressed: () => _cambiarDia(-1),
            icon: const Icon(
              Icons.chevron_left_rounded,
              color: _kVerdeContinental,
              size: 22,
            ),
            tooltip: 'Día anterior',
            visualDensity: VisualDensity.compact,
          ),
          Expanded(
            child: InkWell(
              onTap: _elegirFechaCalendario,
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(
                      Icons.calendar_today_rounded,
                      size: 14,
                      color: _kVerdeContinental,
                    ),
                    const SizedBox(width: 7),
                    Text(
                      _etiquetaFechaSeleccionada(),
                      style: const TextStyle(
                        color: _kTexto,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton(
            onPressed: _esHoy ? null : () => _cambiarDia(1),
            icon: Icon(
              Icons.chevron_right_rounded,
              color: _esHoy ? const Color(0xFFCBD5E1) : _kVerdeContinental,
              size: 22,
            ),
            tooltip: 'Día siguiente',
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  Widget _kpis() {
    return Row(
      children: [
        _kpiCard(
          icono: Icons.gavel_rounded,
          color: _kVerdeContinental,
          fondo: _kVerdeClaro,
          valor: '${_sanciones.length}',
          etiqueta: 'Registradas',
          tipo: 'todas',
        ),
        const SizedBox(width: 8),
        _kpiCard(
          icono: Icons.pending_actions_rounded,
          color: _kAmbar,
          fondo: const Color(0xFFFEF3C7),
          valor: '$_pendientes',
          etiqueta: 'Pendientes',
          tipo: 'pendientes',
        ),
        const SizedBox(width: 8),
        _kpiCard(
          icono: Icons.check_circle_rounded,
          color: _kVerdeActivo,
          fondo: const Color(0xFFD1FAE5),
          valor: '$_cumplidas',
          etiqueta: 'Cumplidas',
          tipo: 'cumplidas',
        ),
      ],
    );
  }

  Widget _kpiCard({
    required IconData icono,
    required Color color,
    required Color fondo,
    required String valor,
    required String etiqueta,
    required String tipo,
  }) {
    final isSelected = _filtro == tipo;

    return Expanded(
      child: GestureDetector(
        onTap: () {
          setState(() {
            _filtro = _filtro == tipo ? 'todas' : tipo;
          });
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
          decoration: BoxDecoration(
            color: fondo.withValues(alpha: 0.8),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: isSelected ? color : color.withValues(alpha: 0.25),
              width: isSelected ? 2 : 1,
            ),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: color.withValues(alpha: 0.25),
                      blurRadius: 8,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : null,
          ),
          child: Column(
            children: [
              Icon(icono, color: color, size: 22),
              const SizedBox(height: 4),
              Text(
                valor,
                style: const TextStyle(
                  color: _kTexto,
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                etiqueta,
                style: TextStyle(
                  color: isSelected ? color : _kSlate,
                  fontSize: 11,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _botonWhatsappDirectiva() {
    final limite = _horaLimite ?? '08:00 AM';
    return Row(
      children: [
        Expanded(
          child: ElevatedButton.icon(
            onPressed: () => InformeSancionesWhatsappDialog.mostrar(
              context,
              sanciones: _sanciones,
              ausentes: _ausentes,
              horaLimite: limite,
              fecha: _fechaSeleccionada,
            ),
            icon: const Icon(Icons.chat_rounded, size: 17, color: Colors.white),
            label: const Text(
              'Informe Directiva WhatsApp',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                letterSpacing: 0.1,
              ),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF16A34A),
              foregroundColor: Colors.white,
              elevation: 0,
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: () async {
            final msg = InformeSancionesWhatsappDialog.construirTextoInforme(
              sanciones: _sanciones,
              ausentes: _ausentes,
              horaLimite: limite,
              fecha: _fechaSeleccionada,
            );
            await DialogoInformeWhatsapp.lanzarWhatsappDirecto(
              context,
              texto: msg,
            );
          },
          icon: const Icon(Icons.send_rounded, size: 16, color: Color(0xFF16A34A)),
          label: const Text(
            'Enviar',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.bold,
              color: Color(0xFF16A34A),
            ),
          ),
          style: OutlinedButton.styleFrom(
            side: const BorderSide(color: Color(0xFF16A34A), width: 1.3),
            backgroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
        ),
      ],
    );
  }

  Widget _filtros() {
    // Filtros limpios sin conteos entre paréntesis por solicitud del usuario
    const filtros = <(String, String)>[
      ('todas', 'Todas'),
      ('pendientes', 'Pendientes'),
      ('cumplidas', 'Cumplidas'),
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const ClampingScrollPhysics(),
      child: Row(
        children: [
          for (final (clave, etiqueta) in filtros) ...[
            _chipFiltro(clave, etiqueta),
            if (clave != filtros.last.$1) const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }

  Widget _chipFiltro(String clave, String etiqueta) {
    final activo = _filtro == clave;
    return GestureDetector(
      onTap: () => setState(() => _filtro = clave),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: activo ? _kVerdeContinental : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: activo ? _kVerdeContinental : _kBorde,
            width: activo ? 1.5 : 1.0,
          ),
          boxShadow: [
            BoxShadow(
              color: activo
                  ? const Color(0x3302634C)
                  : Colors.black.withValues(alpha: 0.04),
              blurRadius: 4,
              offset: const Offset(0, 1),
            ),
          ],
        ),
        child: Text(
          etiqueta,
          style: TextStyle(
            color: activo ? Colors.white : _kTexto,
            fontWeight: activo ? FontWeight.w800 : FontWeight.w600,
            fontSize: 12,
          ),
        ),
      ),
    );
  }

  Widget _contenido() {
    if (_cargando) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 60),
        child: Center(
          child: CircularProgressIndicator(color: _kVerdeContinental),
        ),
      );
    }
    if (_error != null) {
      return _estadoError();
    }
    final lista = _filtradas;
    if (lista.isEmpty) {
      return _estadoVacio();
    }
    return Column(
      children: [for (final s in lista) _tarjetaSancion(s)],
    );
  }

  Widget _estadoError() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFFECACA)),
      ),
      child: Column(
        children: [
          const Icon(Icons.cloud_off_rounded, color: _kRojo, size: 38),
          const SizedBox(height: 10),
          Text(
            _error!,
            textAlign: TextAlign.center,
            style: const TextStyle(color: _kSlate, fontSize: 12.5),
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            onPressed: _cargar,
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Reintentar'),
            style: OutlinedButton.styleFrom(
              foregroundColor: _kVerdeContinental,
              side: const BorderSide(color: _kVerdeContinental),
            ),
          ),
        ],
      ),
    );
  }

  bool get _esPuenteBolivia =>
      ReglasAsistencia.esDiaRutaPuenteBolivia(_fechaSeleccionada);

  Widget _estadoPuenteBolivia() {
    final diaAnteriorTelef = _fechaSeleccionada.subtract(const Duration(days: 1));
    const meses = [
      'Ene', 'Feb', 'Mar', 'Abr', 'May', 'Jun',
      'Jul', 'Ago', 'Sep', 'Oct', 'Nov', 'Dic',
    ];
    final etiquetaAnterior =
        '${diaAnteriorTelef.day.toString().padLeft(2, '0')} ${meses[diaAnteriorTelef.month - 1]}';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(22, 28, 22, 26),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0xFFBFDBFE), width: 1.3),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: const BoxDecoration(
              color: Color(0xFFDBEAFE),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.alt_route_rounded,
              color: Color(0xFF1D4ED8),
              size: 34,
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            'Trabajando en Ruta Puente Bolivia',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Color(0xFF1E3A8A),
              fontWeight: FontWeight.w800,
              fontSize: 15.5,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'El ${_etiquetaFechaSeleccionada()} corresponde trabajar en otra ruta (Puente Bolivia). No se controla asistencia ni se generan sanciones de Teleférico en esta fecha.',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Color(0xFF1D4ED8),
              fontSize: 12.5,
              height: 1.4,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: () => _cambiarDia(-1),
            icon: const Icon(
              Icons.arrow_back_rounded,
              size: 16,
              color: Color(0xFF1D4ED8),
            ),
            label: Text(
              'Ver jornada Teleférico ($etiquetaAnterior)',
              style: const TextStyle(
                color: Color(0xFF1D4ED8),
                fontWeight: FontWeight.w800,
                fontSize: 12.5,
              ),
            ),
            style: OutlinedButton.styleFrom(
              backgroundColor: Colors.white,
              side: const BorderSide(color: Color(0xFF93C5FD)),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _estadoVacioConductor() {
    // Si el conductor sí tiene sanción ese día pero eligió un filtro sin coincidencias
    if (_sanciones.isNotEmpty) {
      if (_filtro == 'pendientes') {
        return _tarjetaEstadoConductor(
          fondo: const Color(0xFFECFDF5),
          borde: const Color(0xFFA7F3D0),
          fondoIcono: const Color(0xFFD1FAE5),
          colorIcono: const Color(0xFF059669),
          colorTitulo: const Color(0xFF065F46),
          colorTexto: const Color(0xFF047857),
          icono: Icons.task_alt_rounded,
          titulo: '¡Ya cumpliste tu sanción!',
          descripcion:
              'Completaste todas tus vueltas de castigo correspondientes al ${_etiquetaFechaSeleccionada()}.',
          badge: 'Sin sanciones pendientes',
        );
      }
      if (_filtro == 'cumplidas') {
        return _tarjetaEstadoConductor(
          fondo: const Color(0xFFFFFBEB),
          borde: const Color(0xFFFDE68A),
          fondoIcono: const Color(0xFFFEF3C7),
          colorIcono: const Color(0xFFD97706),
          colorTitulo: const Color(0xFF92400E),
          colorTexto: const Color(0xFFB45309),
          icono: Icons.hourglass_bottom_rounded,
          titulo: 'Tu sanción aún está pendiente',
          descripcion:
              'Todavía tienes vueltas de castigo pendientes por completar para el ${_etiquetaFechaSeleccionada()}.',
          badge: 'Pendiente de cumplir',
        );
      }
    }

    final asist = _miAsistenciaDia;
    final estadoAsist = asist?['estado']?.toString().trim().toLowerCase() ?? '';
    final horaRaw = asist?['hora_llegada']?.toString().trim() ?? '';
    final horaTexto =
        (horaRaw.isNotEmpty && horaRaw != '--:--') ? horaRaw : '';
    final minRetraso = (asist?['minutos_retraso'] as num?)?.toInt() ?? 0;

    // 1. Llegó puntual (asistencia presente / a tiempo)
    if (asist != null && estadoAsist != 'tardanza' && estadoAsist != 'falta') {
      return _tarjetaEstadoConductor(
        fondo: const Color(0xFFECFDF5),
        borde: const Color(0xFFA7F3D0),
        fondoIcono: const Color(0xFFD1FAE5),
        colorIcono: const Color(0xFF059669),
        colorTitulo: const Color(0xFF065F46),
        colorTexto: const Color(0xFF047857),
        icono: Icons.check_circle_rounded,
        titulo: '¡Llegaste puntual!',
        descripcion:
            'El ${_etiquetaFechaSeleccionada()} marcaste tu asistencia a tiempo'
            '${horaTexto.isNotEmpty ? ' a las $horaTexto' : ''} en Ruta Teleférico. '
            'No tienes ninguna sanción en esta fecha.',
        badge: horaTexto.isNotEmpty
            ? 'A tiempo · $horaTexto · Sin sanción'
            : 'A tiempo · Sin sanción',
      );
    }

    // 2. Llegó con tardanza (sin sanción listada)
    if (asist != null && estadoAsist == 'tardanza') {
      return _tarjetaEstadoConductor(
        fondo: const Color(0xFFFFFBEB),
        borde: const Color(0xFFFDE68A),
        fondoIcono: const Color(0xFFFEF3C7),
        colorIcono: const Color(0xFFD97706),
        colorTitulo: const Color(0xFF92400E),
        colorTexto: const Color(0xFFB45309),
        icono: Icons.schedule_rounded,
        titulo: 'Llegaste con tardanza',
        descripcion:
            'El ${_etiquetaFechaSeleccionada()} marcaste llegada tarde'
            '${horaTexto.isNotEmpty ? ' a las $horaTexto' : ''}'
            '${minRetraso > 0 ? ' ($minRetraso min de retraso)' : ''}.',
        badge: horaTexto.isNotEmpty ? 'Tardanza · $horaTexto' : 'Tardanza',
      );
    }

    // 3. No asistió o aún no marcó asistencia
    return _tarjetaEstadoConductor(
      fondo: const Color(0xFFFEF2F2),
      borde: const Color(0xFFFECACA),
      fondoIcono: const Color(0xFFFEE2E2),
      colorIcono: const Color(0xFFDC2626),
      colorTitulo: const Color(0xFF991B1B),
      colorTexto: const Color(0xFFB91C1C),
      icono: Icons.event_busy_rounded,
      titulo: _esHoy
          ? 'Aún no registraste tu asistencia'
          : 'No asististe en esta fecha',
      descripcion: _esHoy
          ? 'Hoy todavía no marcaste tu llegada en Parada A (Villadela). '
              'Recuerda llegar antes de las ${_horaLimite ?? '08:00 AM'} para evitar +2 vueltas de castigo.'
          : 'El ${_etiquetaFechaSeleccionada()} no registraste asistencia en Ruta Teleférico.',
      badge: _esHoy ? 'Sin marcar hoy' : 'Inasistencia',
    );
  }

  Widget _tarjetaEstadoConductor({
    required Color fondo,
    required Color borde,
    required Color fondoIcono,
    required Color colorIcono,
    required Color colorTitulo,
    required Color colorTexto,
    required IconData icono,
    required String titulo,
    required String descripcion,
    required String badge,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(22, 28, 22, 26),
      decoration: BoxDecoration(
        color: fondo,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: borde, width: 1.3),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: fondoIcono,
              shape: BoxShape.circle,
            ),
            child: Icon(
              icono,
              color: colorIcono,
              size: 34,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            titulo,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: colorTitulo,
              fontWeight: FontWeight.w800,
              fontSize: 15.5,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            descripcion,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: colorTexto,
              fontSize: 12.5,
              height: 1.4,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: borde),
            ),
            child: Text(
              badge,
              style: TextStyle(
                color: colorIcono,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _estadoVacio() {
    if (_esPuenteBolivia) {
      return _estadoPuenteBolivia();
    }
    if (SesionService.instance.usaVistaConductorOperativa) {
      return _estadoVacioConductor();
    }
    final mensaje = switch (_filtro) {
      'pendientes' => 'No hay sanciones pendientes de cumplir.',
      'cumplidas' => 'Todavía no se cerró ninguna sanción.',
      _ => 'No hay sanciones registradas.',
    };

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(24, 34, 24, 34),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: _kBorde),
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: const BoxDecoration(
              color: _kVerdeClaro,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.verified_user_rounded,
              color: _kVerdeContinental,
              size: 36,
            ),
          ),
          const SizedBox(height: 14),
          Text(
            mensaje,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: _kTexto,
              fontWeight: FontWeight.w800,
              fontSize: 14.5,
            ),
          ),
          const SizedBox(height: 5),
          const Text(
            'Las sanciones aparecen aquí en cuanto un conductor marca '
            'asistencia después de la hora límite.',
            textAlign: TextAlign.center,
            style: TextStyle(color: _kSlate, fontSize: 12, height: 1.4),
          ),
        ],
      ),
    );
  }

  Widget _tarjetaSancion(Map<String, dynamic> s) {
    final asignadas = (s['vueltas_asignadas'] as num?)?.toInt() ?? 0;
    final cumplidas = (s['vueltas_cumplidas'] as num?)?.toInt() ?? 0;
    final faltan = (asignadas - cumplidas).clamp(0, asignadas);
    final cumplida = _esCumplida(s);
    final progreso = asignadas <= 0
        ? 0.0
        : (cumplidas / asignadas).clamp(0.0, 1.0).toDouble();

    final nombre = s['conductor_nombre']?.toString() ?? 'Conductor';
    final foto = s['conductor_foto']?.toString();
    final unidad = s['numero_interno']?.toString();
    final punto = s['punto_nombre']?.toString();
    final motivo = s['motivo']?.toString() ?? '';
    final llegada = (s['hora_llegada'] ?? s['hora'] ?? '--:--').toString();
    final retraso = (s['minutos_retraso'] as num?)?.toInt() ?? 0;
    final fecha = _fechaBonita(s['fecha']?.toString());

    final subtitulo = <String>[
      if (unidad != null && unidad.isNotEmpty) 'Unidad $unidad',
      if (punto != null && punto.isNotEmpty) punto,
    ].join('  •  ');

    if (cumplida) {
      final resumenCompacto = <String>[
        if (unidad != null && unidad.isNotEmpty) 'Unidad $unidad',
        'Llegó: $llegada',
        '$cumplidas/$asignadas vueltas',
      ].join('  •  ');

      return Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xFFA7F3D0), width: 1.2),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.03),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => _abrirMapaVueltasGps(s),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(height: 3, color: _kVerdeActivo),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 11, 14, 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            AvatarConductor(
                              foto: foto,
                              nombre: nombre,
                              radio: 19,
                              fontSize: 11,
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    nombre,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: _kTexto,
                                      fontWeight: FontWeight.w800,
                                      fontSize: 14,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    resumenCompacto,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: _kSlate,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFECFDF5),
                                borderRadius: BorderRadius.circular(10),
                                border:
                                    Border.all(color: const Color(0xFFA7F3D0)),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.check_circle_rounded,
                                    color: Color(0xFF02634C),
                                    size: 13,
                                  ),
                                  SizedBox(width: 4),
                                  Text(
                                    'CUMPLIDA',
                                    style: TextStyle(
                                      color: Color(0xFF02634C),
                                      fontSize: 10,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 0.3,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFECFDF5),
                            borderRadius: BorderRadius.circular(12),
                            border:
                                Border.all(color: const Color(0xFF6EE7B7)),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(
                                Icons.route_rounded,
                                color: _kVerdeContinental,
                                size: 17,
                              ),
                              const SizedBox(width: 7),
                              Flexible(
                                child: Text(
                                  'Ver vueltas cumplidas ($cumplidas/$asignadas) • Mapa GPS',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: _kVerdeContinental,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              const Icon(
                                Icons.chevron_right_rounded,
                                color: _kVerdeContinental,
                                size: 18,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final colorEstado = cumplida ? _kVerdeActivo : _kRojo;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _kBorde),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Column(
          children: [
            Container(height: 3.5, color: colorEstado),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      AvatarConductor(
                        foto: foto,
                        nombre: nombre,
                        radio: 23,
                        fontSize: 12.5,
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              nombre,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: _kTexto,
                                fontWeight: FontWeight.w800,
                                fontSize: 14.5,
                              ),
                            ),
                            if (subtitulo.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                subtitulo,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: _kSlate,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      _chipEstado(cumplida),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _cajaHorarios(llegada: llegada, retraso: retraso),
                  if (motivo.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.info_outline_rounded,
                            size: 15, color: _kSlate),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            motivo,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: _kSlate,
                              fontSize: 11.5,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const Text(
                        'Progreso de la sanción',
                        style: TextStyle(
                          color: _kTexto,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '$cumplidas de $asignadas vueltas',
                        style: TextStyle(
                          color: cumplida ? _kVerdeContinental : _kAmbar,
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: progreso,
                      minHeight: 8,
                      backgroundColor: const Color(0xFFEEF2F7),
                      color: cumplida ? _kVerdeActivo : _kVerdeContinental,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(
                        cumplida
                            ? Icons.check_circle_rounded
                            : Icons.hourglass_bottom_rounded,
                        size: 14,
                        color: cumplida ? _kVerdeActivo : _kAmbar,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          cumplida
                              ? 'Sanción cerrada • meta completada'
                              : 'Cierre bloqueado • faltan $faltan vuelta(s)',
                          style: TextStyle(
                            color: cumplida
                                ? const Color(0xFF065F46)
                                : const Color(0xFFB45309),
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      _miniChip(fecha, _kSlate),
                      const SizedBox(width: 6),
                      _miniChip(
                        _etiquetaOrigen(s['origen']?.toString()),
                        _kSlate,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _accion(s, cumplida: cumplida, faltan: faltan),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chipEstado(bool cumplida) {
    final color = cumplida ? const Color(0xFF02634C) : const Color(0xFFDC2626);
    final bg = cumplida ? const Color(0xFFECFDF5) : const Color(0xFFFEF2F2);
    final border = cumplida ? const Color(0xFFA7F3D0) : const Color(0xFFFECACA);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: border),
      ),
      child: Text(
        cumplida ? 'CUMPLIDA' : 'PENDIENTE',
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  Widget _cajaHorarios({required String llegada, required int retraso}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _kBorde),
      ),
      child: Row(
        children: [
          Expanded(
            child: _datoHorario(
              icono: Icons.alarm_rounded,
              etiqueta: 'Límite',
              valor: _horaLimite ?? '08:00 AM',
              color: _kSlate,
            ),
          ),
          Container(width: 1, height: 30, color: _kBorde),
          Expanded(
            child: _datoHorario(
              icono: Icons.schedule_rounded,
              etiqueta: 'Llegó:',
              valor: retraso > 0 ? '$llegada  (+$retraso min)' : llegada,
              color: retraso > 0 ? _kRojo : _kVerdeActivo,
            ),
          ),
        ],
      ),
    );
  }

  Widget _datoHorario({
    required IconData icono,
    required String etiqueta,
    required String valor,
    required Color color,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icono, size: 13, color: color),
            const SizedBox(width: 4),
            Text(
              etiqueta,
              style: const TextStyle(
                color: _kSlate,
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 3),
        Text(
          valor,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: color,
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }

  Widget _miniChip(String texto, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Text(
        texto,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _accion(
    Map<String, dynamic> sancion, {
    required bool cumplida,
    required int faltan,
  }) {
    if (cumplida) {
      final asignadas = (sancion['vueltas_asignadas'] as num?)?.toInt() ?? 2;
      final cumplidas = (sancion['vueltas_cumplidas'] as num?)?.toInt() ?? asignadas;
      return InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _abrirMapaVueltasGps(sancion),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xFFECFDF5),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFA7F3D0)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.verified_rounded, color: Color(0xFF02634C), size: 19),
              const SizedBox(width: 7),
              Text(
                'Sanción cumplida ($cumplidas/$asignadas) • Ver vueltas GPS',
                style: const TextStyle(
                  color: Color(0xFF02634C),
                  fontWeight: FontWeight.w800,
                  fontSize: 12.5,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (!_puedeEditar) {
      return SizedBox(
        width: double.infinity,
        child: ElevatedButton.icon(
          onPressed: () => _abrirMapaVueltasGps(sancion),
          icon: const Icon(Icons.satellite_alt_rounded, size: 18, color: Colors.white),
          label: Text(
            'Cumplir vueltas con GPS (faltan $faltan)',
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 13,
              color: Colors.white,
            ),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: _kVerdeContinental,
            foregroundColor: Colors.white,
            elevation: 2,
            padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ElevatedButton(
          onPressed: _registrando ? null : () => _registrarVuelta(sancion),
          style: ElevatedButton.styleFrom(
            backgroundColor: _kVerdeContinental,
            foregroundColor: Colors.white,
            disabledBackgroundColor: _kSlate,
            disabledForegroundColor: Colors.white70,
            elevation: 2,
            padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (_registrando)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              else
                const Icon(
                  Icons.add_task_rounded,
                  size: 18,
                  color: Colors.white,
                ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'Registrar vuelta (faltan $faltan)',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    color: Colors.white,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  'MANUAL',
                  style: TextStyle(
                    color: _kVerdeContinental,
                    fontWeight: FontWeight.w900,
                    fontSize: 10,
                    letterSpacing: 0.6,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => _abrirMapaVueltasGps(sancion),
          icon: const Icon(
            Icons.route_rounded,
            size: 17,
            color: _kVerdeContinental,
          ),
          label: const Text(
            'Ver recorrido GPS de vueltas',
            style: TextStyle(
              color: _kVerdeContinental,
              fontWeight: FontWeight.w700,
              fontSize: 12.5,
            ),
          ),
          style: OutlinedButton.styleFrom(
            side: const BorderSide(color: Color(0xFFA8E6C8), width: 1.3),
            backgroundColor: const Color(0xFFF0FDF4),
            padding: const EdgeInsets.symmetric(vertical: 10),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
      ],
    );
  }

  String _etiquetaOrigen(String? origen) {
    switch (origen) {
      case 'tardanza_auto':
        return 'Automática';
      case 'manual':
        return 'Manual';
      case 'demo_castigo':
      case 'simulado':
        return 'Manual';
      default:
        return 'Origen desconocido';
    }
  }

  String _fechaBonita(String? iso) {
    if (iso == null || iso.isEmpty) return '--/--/----';
    final partes = iso.split('-');
    if (partes.length != 3) return iso;
    return '${partes[2]}/${partes[1]}/${partes[0]}';
  }
}
