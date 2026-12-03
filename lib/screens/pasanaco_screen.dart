import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../core/cronograma_cuotas.dart';
import '../core/formato_moneda.dart';
import '../core/permisos.dart';
import '../services/economia_repo.dart';
import '../services/sesion_service.dart';
import '../services/supabase_sync_service.dart';
import '../widgets/app_snackbar.dart';
import '../widgets/avatar_conductor.dart';
import 'cuotas/widgets/dialogo_cobro.dart';
import 'cuotas/widgets/dialogo_recibo_modal.dart';
import 'cuotas/widgets/selector_conductores_sheet.dart';
import 'cuotas/widgets/selector_dia_mes_dialog.dart';

const _kVerdeOscuro = Color(0xFF02634C);
const _kVerdeMedio = Color(0xFF047857);
const _kVerdeClaro = Color(0xFF34D399);
const _kTeal = Color(0xFF0D9488);
const _kMintBg = Color(0xFFE8F5EF);
const _kFondo = Color(0xFFF8FAFC);
const _kSlateDark = Color(0xFF0F172A);
const _kSlateMuted = Color(0xFF64748B);

String _formatearFechaCorta(String? iso) {
  if (iso == null || iso.trim().isEmpty) return '—';
  final limpia = iso.trim().length >= 10
      ? iso.trim().substring(0, 10)
      : iso.trim();
  final partes = limpia.split('-');
  if (partes.length != 3) return limpia;
  return '${partes[2]}/${partes[1]}/${partes[0]}';
}

String _formatearFechaConDia(DateTime d) {
  const dias = ['Lun', 'Mar', 'Mié', 'Jue', 'Vie', 'Sáb', 'Dom'];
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
  final diaSem = dias[(d.weekday - 1).clamp(0, 6)];
  final mes = meses[(d.month - 1).clamp(0, 11)];
  return '$diaSem ${d.day.toString().padLeft(2, '0')} $mes ${d.year}';
}

String _formatearIsoConDia(String? iso) {
  if (iso == null || iso.trim().isEmpty) return '—';
  final limpia = iso.trim().length >= 10
      ? iso.trim().substring(0, 10)
      : iso.trim();
  final dt = DateTime.tryParse(limpia);
  if (dt == null) return _formatearFechaCorta(iso);
  return _formatearFechaConDia(dt);
}

String _fmtIso(DateTime d) {
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// Parsea la fecha límite de pago de una ronda (`YYYY-MM-DD`) como fecha local sin hora.
DateTime? _parseFechaSoloDia(String? iso) {
  if (iso == null || iso.trim().length < 10) return null;
  final partes = iso.trim().substring(0, 10).split('-');
  if (partes.length != 3) return null;
  final y = int.tryParse(partes[0]);
  final m = int.tryParse(partes[1]);
  final d = int.tryParse(partes[2]);
  if (y == null || m == null || d == null) return null;
  return DateTime(y, m, d);
}

/// Devuelve la fecha exacta a partir de la cual se habilita una ronda:
/// el mismo día de su fecha de pago (`fecha_limite`), sin abrirse días antes.
DateTime? _fechaHabilitacionRonda(Map<String, dynamic> r) {
  return _parseFechaSoloDia(r['fecha_limite']?.toString());
}

/// Indica si una ronda aún no llega a su fecha de pago y debe mostrarse
/// en gris/bloqueada ("PROGRAMADO" / "PRÓXIMA") sin permitir cobrar ni entregar todavía.
bool _esRondaFuturaBloqueada(Map<String, dynamic> r) {
  final estado = r['estado']?.toString().toLowerCase() ?? 'pendiente';
  if (estado == 'entregada') return false;
  final pagados = (r['aportes_pagados'] as num?)?.toInt() ?? 0;
  final recaudado = (r['total_recaudado'] as num?)?.toDouble() ?? 0.0;
  if (pagados > 0 || recaudado > 0.01) return false;

  final fechaHab = _fechaHabilitacionRonda(r);
  if (fechaHab == null) return false;
  final ahora = DateTime.now();
  final hoy = DateTime(ahora.year, ahora.month, ahora.day);
  return hoy.isBefore(fechaHab);
}

/// Vista E11: Pasanaku (Gestión de fondos rotativos, sorteo transparente de turnos,
/// doble calendario de pago vs. entrega de pozo, cobros y actas de entrega).
class PasanacoScreen extends StatefulWidget {
  const PasanacoScreen({super.key});

  @override
  State<PasanacoScreen> createState() => _PasanacoScreenState();
}

class _PasanacoScreenState extends State<PasanacoScreen> {
  List<Map<String, dynamic>> _pasanacos = [];
  bool _isLoading = true;
  bool _huboCambios = false;

  @override
  void initState() {
    super.initState();
    SupabaseSyncService.instance.cambiosRemotosNotifier.addListener(
      _onCambiosRemotos,
    );
    _cargarPasanacos();
  }

  @override
  void dispose() {
    SupabaseSyncService.instance.cambiosRemotosNotifier.removeListener(
      _onCambiosRemotos,
    );
    super.dispose();
  }

  void _onCambiosRemotos() {
    if (mounted) _cargarPasanacos(silencioso: true);
  }

  Future<void> _cargarPasanacos({bool silencioso = false}) async {
    if (!silencioso) {
      setState(() => _isLoading = true);
    }
    try {
      final lista = await EconomiaRepo.instance.listarPasanacos();
      if (mounted) {
        setState(() {
          _pasanacos = lista;
          _isLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _abrirCrearPasanaco() async {
    final idCreado = await Navigator.push<String>(
      context,
      MaterialPageRoute(builder: (_) => const CrearPasanacoScreen()),
    );
    if (idCreado != null && idCreado.isNotEmpty && mounted) {
      _huboCambios = true;
      await _cargarPasanacos();
      if (!mounted) return;
      final puedeEditar = Permisos.puedeEditar(
        SesionService.instance.rol,
        Permisos.moduloControlEconomico,
      );
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => PasanacoDetalleScreen(
            idPasanaco: idCreado,
            puedeEditar: puedeEditar,
          ),
        ),
      );
      _cargarPasanacos();
    }
  }

  Future<void> _confirmarEliminarPasanaco(Map<String, dynamic> p) async {
    final nombre = p['nombre']?.toString() ?? 'Pasanaku';
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.delete_outline_rounded, color: Colors.red),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Eliminar Pasanaku',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
            ),
          ],
        ),
        content: Text(
          '¿Estás seguro de eliminar "$nombre" y todas sus rondas y cuotas asociadas? Esta acción no se puede deshacer.',
          style: const TextStyle(fontSize: 13.5, color: Color(0xFF475569)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              'Cancelar',
              style: TextStyle(color: _kSlateMuted),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirmar == true) {
      try {
        await EconomiaRepo.instance.eliminarPasanaco(
          p['id_pasanaco'].toString(),
        );
        _huboCambios = true;
        await _cargarPasanacos();
        if (mounted) {
          AppSnackBar.exito(context, 'Pasanaku eliminado correctamente.');
        }
      } catch (e) {
        if (mounted) {
          AppSnackBar.error(context, 'Error al eliminar: $e');
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final puedeEditar = Permisos.puedeEditar(
      SesionService.instance.rol,
      Permisos.moduloControlEconomico,
    );
    final topPadding = MediaQuery.of(context).padding.top;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        Navigator.pop(context, _huboCambios);
      },
      child: Scaffold(
        backgroundColor: _kFondo,
        floatingActionButton: puedeEditar
            ? FloatingActionButton.extended(
                onPressed: _abrirCrearPasanaco,
                backgroundColor: _kVerdeOscuro,
                foregroundColor: Colors.white,
                elevation: 4,
                icon: const Icon(Icons.add_rounded, color: Colors.white),
                label: const Text(
                  'Nuevo Pasanaku',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(30),
                ),
              )
            : null,
        body: Column(
          children: [
            // Cabecera curva verde corporativa
            Container(
              width: double.infinity,
              decoration: const BoxDecoration(
                color: _kVerdeOscuro,
                borderRadius: BorderRadius.vertical(
                  bottom: Radius.circular(30),
                ),
              ),
              padding: EdgeInsets.fromLTRB(16, topPadding + 8, 16, 20),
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
                        onPressed: () => Navigator.pop(context, _huboCambios),
                      ),
                      Row(
                        children: [
                          IconButton(
                            icon: const Icon(
                              Icons.refresh_rounded,
                              color: Colors.white,
                              size: 22,
                            ),
                            tooltip: 'Recargar',
                            onPressed: _cargarPasanacos,
                          ),
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: const Icon(
                              Icons.savings_rounded,
                              color: _kVerdeOscuro,
                              size: 22,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Pasanaku Sindicato',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 26,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -0.4,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Sorteo transparente de turnos, fechas de pago y entrega de pozo.',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.85),
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),

            // Cuerpo
            Expanded(
              child: _isLoading
                  ? const Center(
                      child: CircularProgressIndicator(color: _kVerdeOscuro),
                    )
                  : _pasanacos.isEmpty
                  ? _buildEmptyState(puedeEditar)
                  : RefreshIndicator(
                      color: _kVerdeOscuro,
                      onRefresh: _cargarPasanacos,
                      child: ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 18, 16, 95),
                        itemCount: _pasanacos.length,
                        itemBuilder: (ctx, i) =>
                            _buildCardPasanaco(_pasanacos[i], puedeEditar),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(bool puedeEditar) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: const BoxDecoration(
                color: _kMintBg,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.savings_rounded,
                size: 44,
                color: _kVerdeOscuro,
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'No hay pasanakus registrados',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: _kSlateDark,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Organiza un fondo rotativo eligiendo a los conductores participantes, separando el día de pago del día de recojo del pozo y sorteando los turnos en vivo.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                color: _kSlateMuted,
                height: 1.4,
              ),
            ),
            if (puedeEditar) ...[
              const SizedBox(height: 22),
              ElevatedButton.icon(
                onPressed: _abrirCrearPasanaco,
                icon: const Icon(Icons.add_rounded, color: Colors.white),
                label: const Text(
                  'Crear Primer Pasanaku',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 14.5,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _kVerdeOscuro,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 14,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCardPasanaco(Map<String, dynamic> p, bool puedeEditar) {
    final idPasanaco = p['id_pasanaco'].toString();
    final nombre = p['nombre']?.toString() ?? 'Pasanaku';
    final aporte = (p['monto_aporte'] as num?)?.toDouble() ?? 0.0;
    final periodicidad = p['periodicidad']?.toString() ?? 'semanal';
    final estado = p['estado']?.toString().toLowerCase() ?? 'activo';
    final sorteoConfirmado =
        ((p['sorteo_confirmado'] as num?)?.toInt() ?? 0) == 1;
    final totalRondas = (p['total_rondas'] as num?)?.toInt() ?? 0;
    final participantes = (p['cantidad_participantes'] as num?)?.toInt() ?? 0;
    final rondasEntregadas = (p['rondas_entregadas'] as num?)?.toInt() ?? 0;
    final diasMargen = (p['dias_margen_entrega'] as num?)?.toInt() ?? 2;
    final pozoEstimado = aporte * participantes;

    final bool sorteoListo = sorteoConfirmado || totalRondas > 0;
    final bool isFinalizado = estado == 'finalizado';

    String badgeTexto;
    Color badgeBg;
    Color badgeColor;
    if (isFinalizado) {
      badgeTexto = 'FINALIZADO';
      badgeBg = const Color(0xFFE2E8F0);
      badgeColor = const Color(0xFF475569);
    } else if (!sorteoListo) {
      badgeTexto = 'FALTA SORTEAR TURNOS';
      badgeBg = const Color(0xFFFEF3C7);
      badgeColor = const Color(0xFFB45309);
    } else {
      badgeTexto = 'ACTIVO · EN CURSO';
      badgeBg = _kMintBg;
      badgeColor = _kVerdeOscuro;
    }

    final double progreso = participantes > 0
        ? (rondasEntregadas / participantes).clamp(0.0, 1.0)
        : 0.0;

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE2E8F0), width: 1.2),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () async {
            await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => PasanacoDetalleScreen(
                  idPasanaco: idPasanaco,
                  puedeEditar: puedeEditar,
                ),
              ),
            );
            _huboCambios = true;
            _cargarPasanacos();
          },
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 50,
                      height: 50,
                      decoration: BoxDecoration(
                        color: isFinalizado
                            ? const Color(0xFFF1F5F9)
                            : _kMintBg,
                        borderRadius: BorderRadius.circular(15),
                      ),
                      child: Icon(
                        Icons.savings_rounded,
                        color: isFinalizado ? _kSlateMuted : _kVerdeOscuro,
                        size: 26,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            nombre,
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 16,
                              color: _kSlateDark,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: badgeBg,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  badgeTexto,
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    color: badgeColor,
                                  ),
                                ),
                              ),
                              Text(
                                '1er pago: ${_formatearFechaCorta(p['fecha_inicio']?.toString())} · Recojo +$diasMargen d',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: _kSlateMuted,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          formatearBs(aporte),
                          style: const TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 16,
                            color: _kVerdeOscuro,
                          ),
                        ),
                        Text(
                          'por $periodicidad',
                          style: const TextStyle(
                            fontSize: 11,
                            color: _kSlateMuted,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _itemResumen(
                        icono: Icons.people_alt_rounded,
                        titulo: 'Participantes',
                        valor: '$participantes choferes',
                      ),
                      _itemResumen(
                        icono: Icons.account_balance_wallet_rounded,
                        titulo: 'Pozo por Turno',
                        valor: formatearBs(pozoEstimado),
                      ),
                      _itemResumen(
                        icono: Icons.published_with_changes_rounded,
                        titulo: 'Entregas',
                        valor: '$rondasEntregadas / $participantes',
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: LinearProgressIndicator(
                          value: progreso,
                          minHeight: 6,
                          backgroundColor: const Color(0xFFE2E8F0),
                          valueColor: const AlwaysStoppedAnimation<Color>(
                            _kVerdeOscuro,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      !sorteoListo
                          ? 'Ir al sorteo en vivo'
                          : 'Ver rondas y turnos',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: _kVerdeOscuro,
                      ),
                    ),
                    const SizedBox(width: 4),
                    const Icon(
                      Icons.arrow_forward_ios_rounded,
                      size: 12,
                      color: _kVerdeOscuro,
                    ),
                    if (puedeEditar) ...[
                      const SizedBox(width: 6),
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => _confirmarEliminarPasanaco(p),
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(
                            Icons.delete_outline_rounded,
                            size: 18,
                            color: Color(0xFF94A3B8),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _itemResumen({
    required IconData icono,
    required String titulo,
    required String valor,
  }) {
    return Row(
      children: [
        Icon(icono, size: 16, color: _kVerdeOscuro),
        const SizedBox(width: 6),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              titulo,
              style: const TextStyle(fontSize: 10, color: _kSlateMuted),
            ),
            Text(
              valor,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: _kSlateDark,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// =============================================================================
// PANTALLA DE CREACIÓN DE PASANAKU (CON SEPARACIÓN DE FECHAS Y PREVIEW)
// =============================================================================
class CrearPasanacoScreen extends StatefulWidget {
  const CrearPasanacoScreen({super.key});

  @override
  State<CrearPasanacoScreen> createState() => _CrearPasanacoScreenState();
}

class _CrearPasanacoScreenState extends State<CrearPasanacoScreen> {
  final _nombreCtrl = TextEditingController(
    text: 'Pasanaku Continental ${DateTime.now().year}',
  );
  final _montoCtrl = TextEditingController(text: '200');

  String _periodicidad = 'semanal'; // 'semanal' | 'mensual'
  int _diaSemana = 2; // 1 = Lunes .. 7 = Domingo (Martes por defecto)
  int _diaMes = 15; // Día del mes (1..31)
  bool _esFinDeMes = false;
  late DateTime _fechaPrimerPago;
  static const int _diasMargenEntrega = 1; // Plazo 1 día: entrega al día siguiente

  List<Map<String, dynamic>> _conductoresActivos = [];
  Set<String> _seleccionados = {};
  bool _cargandoConductores = true;
  bool _guardando = false;

  @override
  void initState() {
    super.initState();
    _fechaPrimerPago = _calcularPrimeraFechaPorRegla();
    _cargarConductores();
  }

  /// Calcula la próxima fecha válida (>= hoy) según la regla elegida:
  /// - Semanal: próximo día de la semana [_diaSemana].
  /// - Mensual: próximo [_diaMes] o fin de mes [_esFinDeMes].
  DateTime _calcularPrimeraFechaPorRegla({DateTime? desde}) {
    final now = DateTime.now();
    final ref = desde ?? DateTime(now.year, now.month, now.day);

    if (_periodicidad == 'semanal') {
      var cursor = ref;
      while (cursor.weekday != _diaSemana) {
        cursor = cursor.add(const Duration(days: 1));
      }
      return cursor;
    }

    var anio = ref.year;
    var mes = ref.month;
    while (true) {
      final ultimoDia = DateTime(anio, mes + 1, 0).day;
      final diaEfectivo = _esFinDeMes
          ? ultimoDia
          : (_diaMes > ultimoDia ? ultimoDia : _diaMes);
      final candidata = DateTime(anio, mes, diaEfectivo);
      if (!candidata.isBefore(ref)) {
        return candidata;
      }
      mes++;
      if (mes > 12) {
        mes = 1;
        anio++;
      }
    }
  }

  Future<void> _abrirSelectorDiaMes() async {
    final res = await SelectorDiaMesDialog.mostrar(
      context,
      diaActual: _diaMes,
      esFinDeMes: _esFinDeMes,
    );
    if (res != null && mounted) {
      setState(() {
        _diaMes = res.dia;
        _esFinDeMes = res.esFinDeMes;
        _fechaPrimerPago = _calcularPrimeraFechaPorRegla();
      });
    }
  }

  @override
  void dispose() {
    _nombreCtrl.dispose();
    _montoCtrl.dispose();
    super.dispose();
  }

  Future<void> _cargarConductores() async {
    try {
      final lista = await EconomiaRepo.instance.listarConductoresActivos();
      if (mounted) {
        setState(() {
          _conductoresActivos = lista;
          _seleccionados = lista
              .map((c) => c['id_conductor']?.toString())
              .whereType<String>()
              .toSet();
          _cargandoConductores = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _cargandoConductores = false);
    }
  }

  DateTime get _fechaPrimeraEntrega =>
      _fechaPrimerPago.add(const Duration(days: _diasMargenEntrega));

  Future<void> _abrirSelectorConductores() async {
    final res = await SelectorConductoresSheet.mostrar(
      context,
      todosConductores: _conductoresActivos,
      idsSeleccionados: _seleccionados,
    );
    if (res != null && mounted) {
      setState(() => _seleccionados = res);
    }
  }

  Future<void> _guardarYContinuarAlSorteo() async {
    final nombre = _nombreCtrl.text.trim();
    final monto = double.tryParse(_montoCtrl.text.trim()) ?? 0.0;

    if (nombre.isEmpty) {
      AppSnackBar.error(context, 'Ingresa un nombre para el Pasanaku.');
      return;
    }
    if (monto < 1) {
      AppSnackBar.error(
        context,
        'El aporte por participante debe ser mayor a Bs. 0.',
      );
      return;
    }
    if (_seleccionados.length < 2) {
      AppSnackBar.error(
        context,
        'Selecciona al menos 2 conductores que deseen participar en el Pasanaku.',
      );
      return;
    }

    setState(() => _guardando = true);
    try {
      final idPasanaco = await EconomiaRepo.instance.crearPasanaco(
        nombre: nombre,
        montoAporte: monto,
        periodicidad: _periodicidad,
        fechaInicio: _fmtIso(_fechaPrimerPago),
        diasMargenEntrega: _diasMargenEntrega,
        diaMesCobro: _periodicidad == 'mensual' ? _diaMes : null,
        esFinDeMes: _periodicidad == 'mensual' ? _esFinDeMes : false,
        idsConductores: _seleccionados.toList(),
      );
      if (mounted) {
        Navigator.pop(context, idPasanaco);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _guardando = false);
        AppSnackBar.error(context, 'Error al crear Pasanaku: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final topPadding = MediaQuery.of(context).padding.top;
    final monto = double.tryParse(_montoCtrl.text.trim()) ?? 0.0;
    final cant = _seleccionados.length;
    final pozoTotal = monto * cant;

    final int diaSemanaEntrega = (_diaSemana % 7) + 1;
    final String reglaEntrega;
    if (_periodicidad == 'semanal') {
      reglaEntrega = 'Todos los ${CronogramaCuotas.nombreDiaSemana(diaSemanaEntrega)}';
    } else if (_esFinDeMes) {
      reglaEntrega = 'Día 1 del mes siguiente';
    } else if (_diaMes <= 27) {
      reglaEntrega = 'Día ${_diaMes + 1} de cada mes';
    } else {
      reglaEntrega = 'Al día siguiente del cobro';
    }

    return Scaffold(
      backgroundColor: _kFondo,
      body: Column(
        children: [
          // Cabecera verde corporativa
          Container(
            width: double.infinity,
            decoration: const BoxDecoration(
              color: _kVerdeOscuro,
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(30)),
            ),
            padding: EdgeInsets.fromLTRB(16, topPadding + 8, 16, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IconButton(
                  icon: const Icon(
                    Icons.arrow_back_ios_new_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: () => Navigator.pop(context),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Configurar Nuevo Pasanaku',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 24,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.4,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Paso 1: Participantes y fechas · Paso 2: Sorteo de turnos en vivo',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.85),
                    fontSize: 12.5,
                  ),
                ),
              ],
            ),
          ),

          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 30),
              children: [
                // 1. DATOS DEL PASANAKU
                _buildSeccionCard(
                  icono: Icons.savings_rounded,
                  titulo: '1. Datos y Monto del Pasanaku',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: _nombreCtrl,
                        style: const TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w600,
                          color: _kSlateDark,
                        ),
                        decoration: InputDecoration(
                          labelText: 'Nombre del Pasanaku',
                          labelStyle: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                          ),
                          hintText: 'Ej. Pasanaku Grupo Continental 2026',
                          prefixIcon: const Icon(
                            Icons.label_important_outline_rounded,
                            color: _kVerdeOscuro,
                          ),
                          filled: true,
                          fillColor: const Color(0xFFF8FAFC),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _montoCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        style: const TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          color: _kSlateDark,
                        ),
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          labelText: 'Aporte por Participante (en cada ronda)',
                          labelStyle: const TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                          ),
                          prefixText: 'Bs. ',
                          prefixStyle: const TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w700,
                            color: _kVerdeOscuro,
                          ),
                          prefixIcon: const Icon(
                            Icons.payments_outlined,
                            color: _kVerdeOscuro,
                          ),
                          filled: true,
                          fillColor: const Color(0xFFF8FAFC),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // 2. FRECUENCIA Y DÍA DE PAGO
                _buildSeccionCard(
                  icono: Icons.calendar_today_rounded,
                  titulo: '2. Frecuencia y Día de Pago',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Frecuencia de cada ronda:',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: _kSlateDark,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          _buildChipPeriodicidad(
                            'semanal',
                            'Semanal',
                            'Cada semana',
                          ),
                          const SizedBox(width: 10),
                          _buildChipPeriodicidad(
                            'mensual',
                            'Mensual',
                            'Una vez al mes',
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Text(
                        _periodicidad == 'semanal'
                            ? 'Día de pago semanal:'
                            : 'Día de pago mensual:',
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: _kSlateDark,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (_periodicidad == 'semanal')
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: const Color(0xFFCBD5E1)),
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<int>(
                              value: _diaSemana,
                              isExpanded: true,
                              icon: const Icon(
                                Icons.keyboard_arrow_down_rounded,
                                color: _kSlateMuted,
                                size: 22,
                              ),
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: _kSlateDark,
                              ),
                              items: List.generate(7, (i) {
                                final dia = i + 1;
                                return DropdownMenuItem<int>(
                                  value: dia,
                                  child: Text(
                                    'Todos los ${CronogramaCuotas.nombreDiaSemana(dia)}',
                                  ),
                                );
                              }),
                              onChanged: (nuevo) {
                                if (nuevo != null) {
                                  setState(() {
                                    _diaSemana = nuevo;
                                    _fechaPrimerPago =
                                        _calcularPrimeraFechaPorRegla();
                                  });
                                }
                              },
                            ),
                          ),
                        )
                      else
                        InkWell(
                          onTap: _abrirSelectorDiaMes,
                          borderRadius: BorderRadius.circular(14),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 13,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: const Color(0xFFCBD5E1),
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.calendar_month_rounded,
                                  color: _kVerdeOscuro,
                                  size: 20,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    _esFinDeMes
                                        ? 'Último día del mes (Fin de mes)'
                                        : 'Día $_diaMes de cada mes',
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: _kSlateDark,
                                    ),
                                  ),
                                ),
                                const Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  color: _kSlateMuted,
                                  size: 22,
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // 3. PARTICIPANTES VOLUNTARIOS
                _buildSeccionCard(
                  icono: Icons.people_alt_rounded,
                  titulo: '3. Conductores que Participan',
                  subtitulo:
                      'Elige únicamente a los conductores que voluntariamente entrarán al Pasanaku.',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Botón abrir selector con buscador
                      InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: _cargandoConductores
                            ? null
                            : _abrirSelectorConductores,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: _kMintBg,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: _kVerdeOscuro.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.person_add_alt_1_rounded,
                                color: _kVerdeOscuro,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '$cant de ${_conductoresActivos.length} conductores seleccionados',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 13.5,
                                        color: _kVerdeOscuro,
                                      ),
                                    ),
                                    const Text(
                                      'Toca aquí para marcar o desmarcar participantes uno por uno',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: _kSlateMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const Icon(
                                Icons.edit_rounded,
                                size: 18,
                                color: _kVerdeOscuro,
                              ),
                            ],
                          ),
                        ),
                      ),
                      // (Se quitó el recuadro informativo "Cada conductor seleccionado aporta su cuota..." por solicitud del usuario)
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // 4. RESUMEN AUTOMÁTICO: ENTREGA AL DÍA SIGUIENTE Y POZO FINAL
                _buildSeccionCard(
                  icono: Icons.event_available_rounded,
                  titulo: '4. Pago al Ganador y Resumen del Pozo',
                  subtitulo:
                      'Cambia automático según el paso 2. El plazo de cobro es de 1 día y se entrega al día siguiente.',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: _kMintBg,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: _kVerdeOscuro.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(9),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Icon(
                                Icons.redeem_rounded,
                                color: _kVerdeOscuro,
                                size: 22,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'ENTREGA AL GANADOR (AL DÍA SIGUIENTE)',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      color: _kVerdeOscuro,
                                      letterSpacing: 0.4,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    reglaEntrega,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                      color: _kVerdeOscuro,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '1ª entrega: ${_formatearFechaConDia(_fechaPrimeraEntrega)}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: _kVerdeMedio,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 14),

                      // Resumen matemático del Pozo al final
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [_kVerdeOscuro, _kVerdeMedio],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'POZO A ENTREGAR EN CADA TURNO',
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.85),
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.4,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  formatearBs(pozoTotal),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 24,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                                Text(
                                  '$cant participantes × ${formatearBs(monto)} = $cant rondas',
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.9),
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: const Icon(
                                Icons.workspace_premium_rounded,
                                color: Colors.white,
                                size: 32,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 22),

                // BOTÓN GUARDAR Y PASAR AL SORTEO
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: ElevatedButton.icon(
                    onPressed: _guardando ? null : _guardarYContinuarAlSorteo,
                    icon: _guardando
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.casino_rounded, color: Colors.white),
                    label: Text(
                      _guardando
                          ? 'Creando Pasanaku...'
                          : 'Crear Pasanaku e Ir al Sorteo de Turnos',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _kVerdeOscuro,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      elevation: 3,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSeccionCard({
    required IconData icono,
    required String titulo,
    String? subtitulo,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: _kMintBg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icono, color: _kVerdeOscuro, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      titulo,
                      style: const TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w800,
                        color: _kSlateDark,
                      ),
                    ),
                    if (subtitulo != null && subtitulo.trim().isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitulo,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: _kSlateMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const Divider(height: 24),
          child,
        ],
      ),
    );
  }

  Widget _buildChipPeriodicidad(String valor, String titulo, String subtitulo) {
    final sel = _periodicidad == valor;
    return Expanded(
      child: GestureDetector(
        onTap: () {
          if (_periodicidad == valor) return;
          setState(() {
            _periodicidad = valor;
            _fechaPrimerPago = _calcularPrimeraFechaPorRegla();
          });
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 10),
          decoration: BoxDecoration(
            color: sel ? _kMintBg : const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: sel ? _kVerdeOscuro : const Color(0xFFCBD5E1),
              width: sel ? 1.6 : 1.0,
            ),
          ),
          child: Column(
            children: [
              Text(
                titulo,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                  color: sel ? _kVerdeOscuro : _kSlateDark,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitulo,
                style: TextStyle(
                  fontSize: 11,
                  color: sel ? _kVerdeMedio : _kSlateMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// =============================================================================
// PANTALLA DE DETALLE DE PASANAKU: SORTEO TRANSPARENTE, RONDAS Y ENTREGAS
// =============================================================================
class PasanacoDetalleScreen extends StatefulWidget {
  final String idPasanaco;
  final bool puedeEditar;

  const PasanacoDetalleScreen({
    super.key,
    required this.idPasanaco,
    required this.puedeEditar,
  });

  @override
  State<PasanacoDetalleScreen> createState() => _PasanacoDetalleScreenState();
}

class _PasanacoDetalleScreenState extends State<PasanacoDetalleScreen>
    with TickerProviderStateMixin {
  late TabController _tabController;
  Map<String, dynamic>? _pasanaco;
  List<Map<String, dynamic>> _participantes = [];
  List<Map<String, dynamic>> _rondas = [];
  List<Map<String, DateTime>> _fechasProyectadas = [];
  bool _isLoading = true;
  bool _primeraCarga = true;
  bool _eliminando = false;

  // Estado del Sorteo en Vivo
  String _modoSorteo = 'ruleta'; // 'ruleta' | 'fichas' | 'random' | 'manual'
  bool _sorteandoTodo = false;
  late AnimationController _wheelCtrl;
  double _anguloActualRuleta = 0.0;
  double _anguloInicioRuleta = 0.0;
  double _anguloDestinoRuleta = 0.0;
  bool _girandoRuleta = false;

  // Estado de Fichas Ocultas (Bolillos)
  final Map<int, int> _turnoPorSlotFicha = {};
  String? _idParticipanteEligiendoFicha;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _wheelCtrl =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 3500),
        )..addListener(() {
          final t = Curves.easeOutQuart.transform(_wheelCtrl.value);
          setState(() {
            _anguloActualRuleta =
                _anguloInicioRuleta +
                (_anguloDestinoRuleta - _anguloInicioRuleta) * t;
          });
        });
    SupabaseSyncService.instance.cambiosRemotosNotifier.addListener(
      _onCambiosRemotos,
    );
    _cargarTodo();
  }

  @override
  void dispose() {
    SupabaseSyncService.instance.cambiosRemotosNotifier.removeListener(
      _onCambiosRemotos,
    );
    _wheelCtrl.dispose();
    _tabController.dispose();
    super.dispose();
  }

  void _onCambiosRemotos() {
    if (mounted && !_girandoRuleta && !_sorteandoTodo && !_eliminando) {
      _cargarTodo(silencioso: true);
    }
  }

  bool get _sorteoConfirmado {
    final flag = (_pasanaco?['sorteo_confirmado'] as num?)?.toInt() ?? 0;
    return flag == 1 || _rondas.isNotEmpty;
  }

  List<Map<String, dynamic>> get _participantesSinTurno => _participantes
      .where((p) => ((p['numero_turno'] as num?)?.toInt() ?? 0) <= 0)
      .toList();

  List<Map<String, dynamic>> get _participantesConTurno {
    final lista = _participantes
        .where((p) => ((p['numero_turno'] as num?)?.toInt() ?? 0) > 0)
        .toList();
    lista.sort(
      (a, b) => ((a['numero_turno'] as num?)?.toInt() ?? 0).compareTo(
        (b['numero_turno'] as num?)?.toInt() ?? 0,
      ),
    );
    return lista;
  }

  List<int> get _turnosDisponibles {
    final usados = _participantesConTurno
        .map((p) => (p['numero_turno'] as num).toInt())
        .toSet();
    return [
      for (int i = 1; i <= _participantes.length; i++)
        if (!usados.contains(i)) i,
    ];
  }

  Map<String, dynamic>? get _participanteActivoSorteo {
    final pendientes = _participantesSinTurno;
    if (pendientes.isEmpty) return null;
    return pendientes
            .where(
              (p) =>
                  p['id_participante'].toString() ==
                  _idParticipanteEligiendoFicha,
            )
            .firstOrNull ??
        pendientes.first;
  }

  Future<void> _cargarTodo({bool silencioso = false}) async {
    if (!silencioso) {
      setState(() => _isLoading = true);
    }
    try {
      final p = await EconomiaRepo.instance.obtenerPasanacoPorId(
        widget.idPasanaco,
      );
      final parts = await EconomiaRepo.instance.participantesPasanaco(
        widget.idPasanaco,
      );
      final ronds = await EconomiaRepo.instance.rondasDePasanaco(
        widget.idPasanaco,
      );

      final fechaBase =
          DateTime.tryParse(p?['fecha_inicio']?.toString() ?? '') ??
          DateTime.now();
      final diasMargen = (p?['dias_margen_entrega'] as num?)?.toInt() ?? 2;
      final periodicidad = p?['periodicidad']?.toString() ?? 'semanal';

      final fechas = EconomiaRepo.calcularFechasRondasPasanaco(
        fechaPrimerPago: fechaBase,
        diasMargenEntrega: diasMargen,
        periodicidad: periodicidad,
        totalRondas: parts.length,
        diaMesObjetivo: (p?['dia_mes_cobro'] as num?)?.toInt(),
        esFinDeMes: (p?['es_fin_de_mes'] as num?)?.toInt() == 1,
      );

      if (mounted) {
        setState(() {
          _pasanaco = p;
          _participantes = parts;
          _rondas = ronds;
          _fechasProyectadas = fechas;
          _isLoading = false;
          _sincronizarBolillosOcultos();
          if (_primeraCarga) {
            _primeraCarga = false;
            // Si aún no se confirmó el sorteo, mostrar primero la pestaña de Sorteo (índice 0)
            // Si ya está confirmado, mostrar la pestaña de Rondas y Pagos (índice 1)
            _tabController.index = _sorteoConfirmado ? 1 : 0;
          }
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _sincronizarBolillosOcultos() {
    final n = _participantes.length;
    final rng = math.Random.secure();
    final usados = _participantesConTurno
        .map((p) => (p['numero_turno'] as num).toInt())
        .toSet();

    // Limpiar slots que ya no corresponden a un turno asignado
    _turnoPorSlotFicha.removeWhere(
      (slot, turno) => slot < 0 || slot >= n || !usados.contains(turno),
    );

    // Ubicar en posiciones aleatorias turnos ya asignados sin slot previo
    final turnosYaMapeados = _turnoPorSlotFicha.values.toSet();
    final libres = [
      for (int i = 0; i < n; i++)
        if (!_turnoPorSlotFicha.containsKey(i)) i,
    ]..shuffle(rng);
    int posLibre = 0;
    for (final turno in usados) {
      if (!turnosYaMapeados.contains(turno) && posLibre < libres.length) {
        _turnoPorSlotFicha[libres[posLibre++]] = turno;
      }
    }

    final pendientes = _participantesSinTurno;
    if (pendientes.isNotEmpty) {
      final existe = pendientes.any(
        (p) => p['id_participante'].toString() == _idParticipanteEligiendoFicha,
      );
      if (!existe) {
        final elegidoAlAzar = pendientes[rng.nextInt(pendientes.length)];
        _idParticipanteEligiendoFicha = elegidoAlAzar['id_participante']
            .toString();
      }
    } else {
      _idParticipanteEligiendoFicha = null;
    }
  }

  // ---------------------------------------------------------------------------
  // DINÁMICA 1: GIRAR LA RULETA VISUAL EN VIVO
  // ---------------------------------------------------------------------------
  Future<void> _girarRuleta() async {
    if (_girandoRuleta) return;
    final candidatos = _participantesSinTurno;
    final turnosDisponibles = _turnosDisponibles;
    if (candidatos.isEmpty || turnosDisponibles.isEmpty) return;

    final choferActual = _participanteActivoSorteo!;

    // Si solo queda 1 turno disponible para el último conductor, asignarlo directamente
    if (turnosDisponibles.length == 1 || candidatos.length == 1) {
      final turnoFinal = turnosDisponibles.first;
      await EconomiaRepo.instance.asignarTurnoParticipantePasanaco(
        idParticipante: choferActual['id_participante'].toString(),
        numeroTurno: turnoFinal,
      );
      await _cargarTodo();
      if (mounted) {
        _mostrarDialogoGanadorTurno(choferActual, turnoFinal);
      }
      return;
    }

    final rng = math.Random.secure();
    final indiceElegido = rng.nextInt(turnosDisponibles.length);
    final turnoGanado = turnosDisponibles[indiceElegido];

    final sliceAngle = (2 * math.pi) / turnosDisponibles.length;
    // En nuestro CustomPainter, la flecha indicadora está arriba (-pi/2).
    // Para que el segmento `indiceElegido` quede exactamente bajo la flecha (-pi/2):
    // angulo + (indiceElegido + 0.5) * sliceAngle = -pi/2 (mod 2*pi)
    final offsetDentroDeSlice = (rng.nextDouble() * 0.5 + 0.25) * sliceAngle;
    final anguloMetaMod =
        (-math.pi / 2) - (indiceElegido * sliceAngle) - offsetDentroDeSlice;

    final vueltasExtra = (6 + rng.nextInt(3)) * 2 * math.pi;
    final baseNormalizada =
        _anguloActualRuleta - (_anguloActualRuleta % (2 * math.pi));

    setState(() {
      _girandoRuleta = true;
      _anguloInicioRuleta = _anguloActualRuleta;
      _anguloDestinoRuleta = baseNormalizada + vueltasExtra + anguloMetaMod;
    });

    await _wheelCtrl.forward(from: 0.0);

    await EconomiaRepo.instance.asignarTurnoParticipantePasanaco(
      idParticipante: choferActual['id_participante'].toString(),
      numeroTurno: turnoGanado,
    );

    if (!mounted) return;
    setState(() => _girandoRuleta = false);
    await _cargarTodo();

    // Si tras este giro solo queda 1 último conductor sin turno, asignarle el último turno automáticamente
    if (_participantesSinTurno.length == 1 && _turnosDisponibles.length == 1) {
      final ultimoRestante = _participantesSinTurno.first;
      final ultimoTurno = _turnosDisponibles.first;
      await EconomiaRepo.instance.asignarTurnoParticipantePasanaco(
        idParticipante: ultimoRestante['id_participante'].toString(),
        numeroTurno: ultimoTurno,
      );
      await _cargarTodo();
    }

    if (mounted) {
      _mostrarDialogoGanadorTurno(choferActual, turnoGanado);
    }
  }

  // ---------------------------------------------------------------------------
  // DINÁMICA 2: DESTAPAR FICHA OCULTA (EL CHOFER TOCA CON SU DEDO)
  // ---------------------------------------------------------------------------
  Future<void> _destaparFichaOculta(int slotIdx) async {
    if (_turnoPorSlotFicha.containsKey(slotIdx)) return;
    final chofer = _participanteActivoSorteo;
    final disponibles = _turnosDisponibles;
    if (chofer == null || disponibles.isEmpty) return;

    final rng = math.Random.secure();
    final turnoGanado = disponibles[rng.nextInt(disponibles.length)];
    _turnoPorSlotFicha[slotIdx] = turnoGanado;

    await EconomiaRepo.instance.asignarTurnoParticipantePasanaco(
      idParticipante: chofer['id_participante'].toString(),
      numeroTurno: turnoGanado,
    );
    await _cargarTodo();

    if (_participantesSinTurno.length == 1 && _turnosDisponibles.length == 1) {
      final ultimoRestante = _participantesSinTurno.first;
      final ultimoTurno = _turnosDisponibles.first;
      await EconomiaRepo.instance.asignarTurnoParticipantePasanaco(
        idParticipante: ultimoRestante['id_participante'].toString(),
        numeroTurno: ultimoTurno,
      );
      await _cargarTodo();
    }

    if (mounted) {
      _mostrarDialogoGanadorTurno(chofer, turnoGanado);
    }
  }

  // ---------------------------------------------------------------------------
  // DINÁMICA 4: SORTEO RÁPIDO AUTOMÁTICO (UN SOLO BOTÓN TODO AL AZAR)
  // ---------------------------------------------------------------------------
  Future<void> _sortearTodosAleatoriamente() async {
    if (_sorteandoTodo) return;
    final pendientes = List<Map<String, dynamic>>.from(_participantesSinTurno);
    final disponibles = List<int>.from(_turnosDisponibles);
    if (pendientes.isEmpty || disponibles.isEmpty) return;

    setState(() => _sorteandoTodo = true);
    try {
      final rng = math.Random.secure();
      pendientes.shuffle(rng);
      disponibles.shuffle(rng);

      final cantidad = math.min(pendientes.length, disponibles.length);
      for (int i = 0; i < cantidad; i++) {
        await EconomiaRepo.instance.asignarTurnoParticipantePasanaco(
          idParticipante: pendientes[i]['id_participante'].toString(),
          numeroTurno: disponibles[i],
        );
      }
      _turnoPorSlotFicha.clear();
      await _cargarTodo();

      if (mounted) {
        AppSnackBar.exito(
          context,
          '¡Listo! Todos los turnos se sortearon aleatoriamente.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _sorteandoTodo = false);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // DINÁMICA 3: ASIGNACIÓN MANUAL (SORTEO EN REUNIÓN CON PAPELITOS)
  // ---------------------------------------------------------------------------
  void _dialogoAsignarTurnoManual(Map<String, dynamic> participante) {
    final total = _participantes.length;
    final mapaOcupados = <int, String>{};
    for (final p in _participantesConTurno) {
      final t = (p['numero_turno'] as num?)?.toInt() ?? 0;
      if (t > 0) {
        mapaOcupados[t] = p['conductor_nombre']?.toString() ?? '';
      }
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.72,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 42,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFCBD5E1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                Text(
                  'Asignar turno a ${participante['conductor_nombre']}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: _kSlateDark,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Selecciona el número de turno que sacó el conductor:',
                  style: TextStyle(fontSize: 12.5, color: _kSlateMuted),
                ),
                const SizedBox(height: 14),
                Flexible(
                  child: SingleChildScrollView(
                    physics: const ClampingScrollPhysics(),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: List.generate(total, (i) {
                        final numTurno = i + 1;
                        final ocupadoPor = mapaOcupados[numTurno];
                        final esActual =
                            ((participante['numero_turno'] as num?)?.toInt() ??
                                    0) ==
                                numTurno;
                        return InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () async {
                            Navigator.pop(ctx);
                            // Si otro tenía ese turno, intercambiarlo o liberarlo
                            if (ocupadoPor != null && !esActual) {
                              final otro = _participantes.firstWhere(
                                (x) =>
                                    ((x['numero_turno'] as num?)?.toInt() ??
                                        0) ==
                                    numTurno,
                              );
                              final turnoAnterior =
                                  (participante['numero_turno'] as num?)
                                      ?.toInt() ??
                                  0;
                              await EconomiaRepo.instance
                                  .asignarTurnoParticipantePasanaco(
                                    idParticipante:
                                        otro['id_participante'].toString(),
                                    numeroTurno: turnoAnterior,
                                  );
                            }
                            await EconomiaRepo.instance
                                .asignarTurnoParticipantePasanaco(
                                  idParticipante:
                                      participante['id_participante']
                                          .toString(),
                                  numeroTurno: numTurno,
                                );
                            _cargarTodo();
                          },
                          child: Container(
                            width: 68,
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            decoration: BoxDecoration(
                              color: esActual
                                  ? _kVerdeOscuro
                                  : (ocupadoPor != null
                                        ? const Color(0xFFF1F5F9)
                                        : _kMintBg),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: esActual
                                    ? _kVerdeOscuro
                                    : const Color(0xFFCBD5E1),
                              ),
                            ),
                            child: Column(
                              children: [
                                Text(
                                  '#$numTurno',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w900,
                                    fontSize: 15,
                                    color: esActual
                                        ? Colors.white
                                        : _kVerdeOscuro,
                                  ),
                                ),
                                Text(
                                  ocupadoPor != null ? 'Ocupado' : 'Libre',
                                  style: TextStyle(
                                    fontSize: 9.5,
                                    color: esActual
                                        ? Colors.white70
                                        : _kSlateMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      }),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _mostrarDialogoGanadorTurno(
    Map<String, dynamic> participante,
    int numeroTurno,
  ) {
    final aporte = (_pasanaco?['monto_aporte'] as num?)?.toDouble() ?? 0.0;
    final pozo = aporte * _participantes.length;
    final fechas =
        (numeroTurno >= 1 && numeroTurno <= _fechasProyectadas.length)
        ? _fechasProyectadas[numeroTurno - 1]
        : null;
    final fPagoStr = fechas != null
        ? _formatearFechaConDia(fechas['fecha_limite_pago']!)
        : '—';
    final fRecojoStr = fechas != null
        ? _formatearFechaConDia(fechas['fecha_entrega_programada']!)
        : '—';

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        contentPadding: const EdgeInsets.all(22),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [_kVerdeOscuro, _kVerdeMedio],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: _kVerdeClaro,
                  width: 1.5,
                ),
              ),
              child: Column(
                children: [
                  const Text(
                    '¡TURNO ASIGNADO!',
                    style: TextStyle(
                      color: Colors.white70,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                      letterSpacing: 1.0,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'TURNO #$numeroTurno',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: 34,
                      letterSpacing: 0.8,
                      height: 1.1,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            AvatarConductor(
              nombre: participante['conductor_nombre']?.toString() ?? '',
              foto: participante['conductor_foto']?.toString(),
              radio: 32,
            ),
            const SizedBox(height: 12),
            Text(
              participante['conductor_nombre']?.toString() ?? '',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w900,
                color: _kSlateDark,
              ),
            ),
            Text(
              'CI: ${participante['conductor_ci']} · Grupo ${participante['conductor_grupo'] ?? '101'}',
              style: const TextStyle(fontSize: 12.5, color: _kSlateMuted),
            ),
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Column(
                children: [
                  Text(
                    'Pozo a recibir: ${formatearBs(pozo)}',
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      color: _kVerdeOscuro,
                    ),
                  ),
                  const Divider(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Aportes se pagan hasta:',
                        style: TextStyle(fontSize: 11.5, color: _kSlateMuted),
                      ),
                      Text(
                        fPagoStr,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: _kSlateDark,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Día que recoge su pozo:',
                        style: TextStyle(fontSize: 11.5, color: _kSlateMuted),
                      ),
                      Text(
                        fRecojoStr,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w900,
                          color: _kVerdeOscuro,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _kVerdeOscuro,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: () => Navigator.pop(ctx),
                child: const Text(
                  'Continuar',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmarReiniciarSorteo() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Text(
          'Reiniciar Sorteo de Turnos',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
        ),
        content: const Text(
          'Se limpiarán los turnos asignados hasta el momento para volver a realizar el sorteo desde el Turno #1.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: _kVerdeOscuro,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sí, reiniciar'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await EconomiaRepo.instance.reiniciarSorteoPasanaco(widget.idPasanaco);
      _turnoPorSlotFicha.clear();
      _idParticipanteEligiendoFicha = null;
      await _cargarTodo();
    }
  }

  Future<void> _confirmarActaDeSorteo() async {
    if (_participantesSinTurno.isNotEmpty) {
      AppSnackBar.error(
        context,
        'Aún faltan ${_participantesSinTurno.length} participante(s) por recibir su turno.',
      );
      return;
    }

    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.verified_user_rounded, color: _kVerdeOscuro),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Confirmar y Cerrar Acta de Sorteo',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
            ),
          ],
        ),
        content: Text(
          'Al confirmar el sorteo:\n\n'
          '1. El orden de los ${_participantes.length} turnos quedará bloqueado oficialmente para transparencia de todos los conductores.\n'
          '2. Se activarán automáticamente las ${_participantes.length} rondas con su Fecha Límite de Pago y su Fecha de Entrega del Pozo.',
          style: const TextStyle(
            fontSize: 13.5,
            color: Color(0xFF334155),
            height: 1.4,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              'Revisar antes',
              style: TextStyle(color: _kSlateMuted),
            ),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: _kVerdeOscuro,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.lock_outline_rounded, size: 18),
            label: const Text('Confirmar y Activar Rondas'),
          ),
        ],
      ),
    );

    if (confirmar == true) {
      try {
        await EconomiaRepo.instance.confirmarSorteoYGenerarCronogramaPasanaco(
          idPasanaco: widget.idPasanaco,
          metodoSorteo: _modoSorteo,
          idUsuario: SesionService.instance.idUsuario ?? 'sistema',
        );
        await _cargarTodo();
        if (mounted) {
          _tabController.index = 1;
          AppSnackBar.exito(
            context,
            'Sorteo confirmado. ¡Rondas y pagos activados!',
          );
        }
      } catch (e) {
        if (mounted) {
          AppSnackBar.error(context, 'Error: $e');
        }
      }
    }
  }

  // ---------------------------------------------------------------------------
  // COBRO DE APORTES DENTRO DE LA RONDA (CON RECIBO OFICIAL VERDE)
  // ---------------------------------------------------------------------------
  void _abrirSheetAportesRonda(Map<String, dynamic> ronda) async {
    // Bloqueo de seguridad: impedir abrir cobros en rondas que aún no llegan a su semana
    if (_esRondaFuturaBloqueada(ronda)) {
      final fHab = _fechaHabilitacionRonda(ronda);
      final fHabStr = fHab != null ? _formatearFechaConDia(fHab) : '';
      AppSnackBar.info(
        context,
        'Esta ronda aún no inicia. Se habilitará el $fHabStr.',
      );
      return;
    }

    final idRonda = ronda['id_ronda'].toString();
    final nroRonda = ronda['numero_ronda']?.toString() ?? '1';
    final fPagoStr = _formatearIsoConDia(ronda['fecha_limite']?.toString());
    final fEntregaStr = _formatearIsoConDia(
      ronda['fecha_entrega_programada']?.toString(),
    );

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _AportesRondaSheet(
        idRonda: idRonda,
        nroRonda: nroRonda,
        beneficiarioNombre: ronda['beneficiario_nombre']?.toString() ?? '',
        fechaLimitePago: fPagoStr,
        fechaEntregaPozo: fEntregaStr,
        montoPozo: (ronda['monto_total'] as num?)?.toDouble() ?? 0.0,
        puedeEditar: widget.puedeEditar,
        onCambio: _cargarTodo,
      ),
    );
    _cargarTodo();
  }

  // ---------------------------------------------------------------------------
  // ENTREGA DEL POZO AL BENEFICIARIO DE LA RONDA
  // ---------------------------------------------------------------------------
  void _confirmarEntregarPozoRonda(Map<String, dynamic> ronda) {
    // Bloqueo de seguridad: impedir entregar en rondas futuras aún bloqueadas
    if (_esRondaFuturaBloqueada(ronda)) {
      final fHab = _fechaHabilitacionRonda(ronda);
      final fHabStr = fHab != null ? _formatearFechaConDia(fHab) : '';
      AppSnackBar.info(
        context,
        'Aún no se puede realizar esta entrega. Disponible desde el $fHabStr.',
      );
      return;
    }

    final total = (ronda['monto_total'] as num?)?.toDouble() ?? 0.0;
    final recaudado = (ronda['total_recaudado'] as num?)?.toDouble() ?? 0.0;
    final pagados = (ronda['aportes_pagados'] as num?)?.toInt() ?? 0;
    final esperados = (ronda['total_aportes_esperados'] as num?)?.toInt() ?? 0;
    final beneficiario = ronda['beneficiario_nombre']?.toString() ?? '';
    final ci = ronda['beneficiario_ci']?.toString() ?? '';
    final foto = ronda['beneficiario_foto']?.toString();
    final nroRonda = ronda['numero_ronda']?.toString() ?? '1';
    final nombrePasanaco = _pasanaco?['nombre']?.toString() ?? 'Pasanaku';
    final faltaRecaudar = (total - recaudado).clamp(0.0, double.infinity);

    // Bloqueo obligatorio: no se permite entregar hasta que TODOS hayan pagado su aporte completo
    if (esperados <= 0 || pagados < esperados || faltaRecaudar > 0.01) {
      final faltantes = (esperados - pagados).clamp(0, esperados);
      AppSnackBar.error(
        context,
        'No se puede entregar todavía. Faltan $faltantes participante(s) por pagar (${formatearBs(faltaRecaudar)}).',
      );
      return;
    }

    final obsCtrl = TextEditingController();

    // Modal de confirmación de entrega con el mismo diseño visual oficial del DialogoReciboModal
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x220F2B5B),
                    blurRadius: 28,
                    offset: Offset(0, 12),
                  ),
                ],
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 18, 22, 22),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    // Fila superior estilo recibo: etiqueta oficial + botón cerrar
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: _kMintBg,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            'ENTREGA · RONDA #$nroRonda',
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: _kVerdeOscuro,
                              letterSpacing: 0.6,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(ctx),
                          icon: const Icon(
                            Icons.close_rounded,
                            color: Color(0xFF94A3B8),
                            size: 22,
                          ),
                          splashRadius: 18,
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),

                    // Insignia circular verde con halo suave idéntica al recibo
                    Container(
                      width: 60,
                      height: 60,
                      decoration: BoxDecoration(
                        color: const Color(0xFFECFDF5),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: const Color(0xFFA7F3D0),
                          width: 2,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(
                              0xFF10B981,
                            ).withValues(alpha: 0.18),
                            blurRadius: 16,
                            offset: const Offset(0, 5),
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.redeem_rounded,
                        color: Color(0xFF059669),
                        size: 32,
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Títulos principales
                    const Text(
                      'Entregar',
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w800,
                        color: _kVerdeOscuro,
                        letterSpacing: -0.3,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 3),
                    const Text(
                      'Sindicato Mixto Continental Trufi',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Color(0xFF64748B),
                        fontWeight: FontWeight.w500,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),

                    // Tarjeta degradada destacada con el monto total a entregar
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        vertical: 14,
                        horizontal: 16,
                      ),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [_kMintBg, Color(0xFFDCFCE7)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: const Color(0xFFA7F3D0)),
                      ),
                      child: Column(
                        children: [
                          const Text(
                            'MONTO A ENTREGAR',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: _kVerdeOscuro,
                              letterSpacing: 0.8,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            formatearBs(total),
                            style: const TextStyle(
                              fontSize: 27,
                              fontWeight: FontWeight.w900,
                              color: _kVerdeOscuro,
                              letterSpacing: -0.5,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 3.5,
                            ),
                            decoration: BoxDecoration(
                              color: _kVerdeOscuro,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons.verified_rounded,
                                  color: Colors.white,
                                  size: 13,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '$esperados DE $esperados APORTES COMPLETOS',
                                  style: const TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white,
                                    letterSpacing: 0.4,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Tarjeta de detalles estilo recibo (Beneficiario, Pasanaku y Turno)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: Column(
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              AvatarConductor(
                                nombre: beneficiario,
                                foto: foto,
                                radio: 17,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'Beneficiario',
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: Color(0xFF64748B),
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      beneficiario,
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w800,
                                        color: _kSlateDark,
                                      ),
                                    ),
                                    if (ci.isNotEmpty)
                                      Text(
                                        'CI: $ci',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: Color(0xFF64748B),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const Divider(height: 18, color: Color(0xFFE2E8F0)),
                          _filaActa('Pasanaku:', nombrePasanaco),
                          const SizedBox(height: 6),
                          _filaActa('Ronda / Turno:', 'Turno #$nroRonda'),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Campo de observación opcional estilizado
                    TextField(
                      controller: obsCtrl,
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Observación de entrega (opcional)',
                        hintText: 'Ej. Entregado en efectivo en parada Villadela',
                        filled: true,
                        fillColor: const Color(0xFFF8FAFC),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(
                            color: Color(0xFFE2E8F0),
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(
                            color: Color(0xFFE2E8F0),
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: const BorderSide(
                            color: _kVerdeOscuro,
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),

                    // Botones inferiores en fila uniforme estilo oficial
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => Navigator.pop(ctx),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: const Color(0xFF475569),
                              side: const BorderSide(color: Color(0xFFCBD5E1)),
                              padding: const EdgeInsets.symmetric(vertical: 13),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            child: const Text(
                              'Cancelar',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13.5,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _kVerdeOscuro,
                              foregroundColor: Colors.white,
                              elevation: 0,
                              padding: const EdgeInsets.symmetric(vertical: 13),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            onPressed: () async {
                              Navigator.pop(ctx);
                              try {
                                await EconomiaRepo.instance
                                    .entregarRondaPasanaco(
                                      ronda['id_ronda'].toString(),
                                      observacion: obsCtrl.text.trim(),
                                    );
                                await _cargarTodo();
                                if (mounted) {
                                  AppSnackBar.exito(
                                    context,
                                    'Entrega de ${formatearBs(total)} registrada para $beneficiario.',
                                  );
                                }
                              } catch (e) {
                                if (mounted) {
                                  AppSnackBar.error(context, 'Error: $e');
                                }
                              }
                            },
                            icon: const Icon(
                              Icons.check_circle_outline_rounded,
                              size: 18,
                            ),
                            label: const Text(
                              'Confirmar Entrega',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 13.5,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Comprobante de entrega ya realizada, con el mismo diseño oficial de DialogoReciboModal.
  void _mostrarActaEntregaPozo(Map<String, dynamic> ronda) {
    final total = (ronda['monto_total'] as num?)?.toDouble() ?? 0.0;
    final beneficiario = ronda['beneficiario_nombre']?.toString() ?? '';
    final ci = ronda['beneficiario_ci']?.toString() ?? '';
    final foto = ronda['beneficiario_foto']?.toString();
    final nroRonda = ronda['numero_ronda']?.toString() ?? '1';
    final nombrePasanaco = _pasanaco?['nombre']?.toString() ?? 'Pasanaku';
    final fEntrega = _formatearIsoConDia(ronda['fecha_entrega']?.toString());
    final obs = ronda['observacion_entrega']?.toString();

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x220F2B5B),
                    blurRadius: 28,
                    offset: Offset(0, 12),
                  ),
                ],
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 18, 22, 22),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: _kMintBg,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Text(
                            'COMPROBANTE OFICIAL',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: _kVerdeOscuro,
                              letterSpacing: 0.6,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(ctx),
                          icon: const Icon(
                            Icons.close_rounded,
                            color: Color(0xFF94A3B8),
                            size: 22,
                          ),
                          splashRadius: 18,
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),
                    Container(
                      width: 60,
                      height: 60,
                      decoration: BoxDecoration(
                        color: const Color(0xFFECFDF5),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: const Color(0xFFA7F3D0),
                          width: 2,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(
                              0xFF10B981,
                            ).withValues(alpha: 0.18),
                            blurRadius: 16,
                            offset: const Offset(0, 5),
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.check_circle_rounded,
                        color: Color(0xFF059669),
                        size: 34,
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Comprobante de Entrega',
                      style: TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w800,
                        color: _kVerdeOscuro,
                        letterSpacing: -0.3,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 3),
                    const Text(
                      'Sindicato Mixto Continental Trufi',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Color(0xFF64748B),
                        fontWeight: FontWeight.w500,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        vertical: 14,
                        horizontal: 16,
                      ),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [_kMintBg, Color(0xFFDCFCE7)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: const Color(0xFFA7F3D0)),
                      ),
                      child: Column(
                        children: [
                          const Text(
                            'MONTO ENTREGADO',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: _kVerdeOscuro,
                              letterSpacing: 0.8,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            formatearBs(total),
                            style: const TextStyle(
                              fontSize: 27,
                              fontWeight: FontWeight.w900,
                              color: _kVerdeOscuro,
                              letterSpacing: -0.5,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 3.5,
                            ),
                            decoration: BoxDecoration(
                              color: _kVerdeOscuro,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.verified_rounded,
                                  color: Colors.white,
                                  size: 13,
                                ),
                                SizedBox(width: 4),
                                Text(
                                  'ENTREGA CONFIRMADA',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              AvatarConductor(
                                nombre: beneficiario,
                                foto: foto,
                                radio: 17,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'Beneficiario',
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: Color(0xFF64748B),
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    Text(
                                      beneficiario,
                                      style: const TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w800,
                                        color: _kSlateDark,
                                      ),
                                    ),
                                    if (ci.isNotEmpty)
                                      Text(
                                        'CI: $ci',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: Color(0xFF64748B),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const Divider(height: 18, color: Color(0xFFE2E8F0)),
                          _filaActa('Pasanaku:', nombrePasanaco),
                          const SizedBox(height: 6),
                          _filaActa('Turno / Ronda:', 'Turno #$nroRonda'),
                          const SizedBox(height: 6),
                          _filaActa('Fecha de Entrega:', fEntrega),
                          if (obs != null && obs.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            _filaActa('Observación:', obs),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _kVerdeOscuro,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text(
                          'Cerrar',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _filaActa(String label, String valor) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 12, color: _kSlateMuted)),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            valor,
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              color: _kSlateDark,
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _confirmarEliminarPasanacoActual() async {
    if (_eliminando) return;
    final nombre = _pasanaco?['nombre']?.toString() ?? 'este Pasanaku';
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: const Row(
          children: [
            Icon(Icons.delete_outline_rounded, color: Colors.red),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Eliminar Pasanaku',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
            ),
          ],
        ),
        content: Text(
          '¿Estás seguro de eliminar "$nombre" junto con todas sus rondas, turnos y cuotas asociadas? Esta acción no se puede deshacer.',
          style: const TextStyle(fontSize: 13.5, color: Color(0xFF475569)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text(
              'Cancelar',
              style: TextStyle(color: _kSlateMuted),
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirmar != true || !mounted) return;
    setState(() => _eliminando = true);
    try {
      await EconomiaRepo.instance.eliminarPasanaco(widget.idPasanaco);
      if (!mounted) return;
      AppSnackBar.exito(context, 'Pasanaku eliminado correctamente.');
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => _eliminando = false);
        AppSnackBar.error(context, 'Error al eliminar: $e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final nombre = _pasanaco?['nombre']?.toString() ?? 'Detalle del Pasanaku';
    final esSoloSorteo = !_sorteoConfirmado;
    final topPadding = MediaQuery.of(context).padding.top;

    return Scaffold(
      backgroundColor: _kFondo,
      body: Column(
        children: [
          // Encabezado verde curvo corporativo (mismo estilo que CuotaDetalleScreen)
          Container(
            width: double.infinity,
            decoration: const BoxDecoration(
              color: _kVerdeOscuro,
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(32)),
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                topPadding + 8,
                16,
                esSoloSorteo ? 20 : 14,
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      IconButton(
                        icon: const Icon(
                          Icons.arrow_back_ios_new_rounded,
                          color: Colors.white,
                          size: 22,
                        ),
                        tooltip: 'Volver',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: () => Navigator.pop(context),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              esSoloSorteo ? 'Sorteo de Turnos' : nombre,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 20,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.3,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              esSoloSorteo
                                  ? '$nombre · ${_participantesConTurno.length}/${_participantes.length} sorteados'
                                  : '${_participantes.length} participantes · ${_rondas.length} rondas',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Colors.white.withValues(alpha: 0.88),
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Material(
                        color: Colors.white.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(12),
                        child: InkWell(
                          onTap: _cargarTodo,
                          borderRadius: BorderRadius.circular(12),
                          child: const Tooltip(
                            message: 'Actualizar',
                            child: SizedBox(
                              width: 40,
                              height: 40,
                              child: Icon(
                                Icons.refresh_rounded,
                                color: Colors.white,
                                size: 21,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (widget.puedeEditar) ...[
                        const SizedBox(width: 8),
                        Material(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          child: InkWell(
                            onTap: _eliminando
                                ? null
                                : _confirmarEliminarPasanacoActual,
                            borderRadius: BorderRadius.circular(12),
                            child: Tooltip(
                              message: 'Eliminar Pasanaku',
                              child: SizedBox(
                                width: 40,
                                height: 40,
                                child: _eliminando
                                    ? const Padding(
                                        padding: EdgeInsets.all(10),
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Color(0xFFDC2626),
                                        ),
                                      )
                                    : const Icon(
                                        Icons.delete_outline_rounded,
                                        color: Color(0xFFDC2626),
                                        size: 21,
                                      ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (!esSoloSorteo) ...[
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: TabBar(
                        controller: _tabController,
                        dividerColor: Colors.transparent,
                        indicatorSize: TabBarIndicatorSize.tab,
                        indicator: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.10),
                              blurRadius: 6,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        labelColor: _kVerdeOscuro,
                        unselectedLabelColor: Colors.white.withValues(
                          alpha: 0.90,
                        ),
                        labelStyle: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 12.5,
                        ),
                        unselectedLabelStyle: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 12.5,
                        ),
                        tabs: const [
                          Tab(
                            height: 40,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.format_list_numbered_rounded,
                                  size: 17,
                                ),
                                SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    'Orden de Turnos',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Tab(
                            height: 40,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.calendar_month_rounded, size: 17),
                                SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    'Rondas y Pagos',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          Expanded(
            child: _isLoading
                ? const Center(
                    child: CircularProgressIndicator(color: _kVerdeOscuro),
                  )
                : esSoloSorteo
                ? _buildTabSorteoYTurnos()
                : TabBarView(
                    controller: _tabController,
                    children: [
                      _buildTabSorteoYTurnos(),
                      _buildTabRondasYPagos(),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  // ===========================================================================
  // PESTAÑA 1: SORTEO EN VIVO (RULETA / FICHAS OCULTAS / MANUAL) Y TURNOS
  // ===========================================================================
  Widget _buildTabSorteoYTurnos() {
    if (_sorteoConfirmado) {
      return _buildListaTurnosConfirmados();
    }

    final pendientes = _participantesSinTurno;
    final turnosDisponibles = _turnosDisponibles;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        // Selector de modalidad de sorteo
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: const Color(0xFFE2E8F0)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.shield_outlined, color: _kVerdeOscuro, size: 20),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Sorteo Transparente en Vivo (Sin Sospechas)',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 14.5,
                        color: _kSlateDark,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'Elige cómo sortear los turnos frente a los conductores participantes:',
                style: TextStyle(fontSize: 12, color: _kSlateMuted),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _buildBotonModoSorteo(
                    keyModo: 'ruleta',
                    icono: Icons.pie_chart_rounded,
                    titulo: 'Ruleta Visual',
                  ),
                  const SizedBox(width: 8),
                  _buildBotonModoSorteo(
                    keyModo: 'fichas',
                    icono: Icons.touch_app_rounded,
                    titulo: 'Fichas Ocultas',
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  _buildBotonModoSorteo(
                    keyModo: 'random',
                    icono: Icons.shuffle_rounded,
                    titulo: 'Al Azar (Todo)',
                  ),
                  const SizedBox(width: 8),
                  _buildBotonModoSorteo(
                    keyModo: 'manual',
                    icono: Icons.edit_note_rounded,
                    titulo: 'Papelitos / Manual',
                  ),
                ],
              ),
            ],
          ),
        ),

        const SizedBox(height: 14),

        // Si ya todos tienen turno pero aún no confirmaron el acta
        if (pendientes.isEmpty)
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: _kMintBg,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: _kVerdeOscuro, width: 1.5),
            ),
            child: Column(
              children: [
                const Icon(
                  Icons.check_circle_rounded,
                  color: _kVerdeOscuro,
                  size: 42,
                ),
                const SizedBox(height: 8),
                const Text(
                  '¡Todos los turnos han sido sorteados!',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    color: _kVerdeOscuro,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'Revisa la tabla inferior con las fechas de pago y recojo de cada turno y confirma el Acta de Sorteo para activar las rondas.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12.5, color: _kSlateDark),
                ),
                if (widget.puedeEditar) ...[
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: ElevatedButton.icon(
                      onPressed: _confirmarActaDeSorteo,
                      icon: const Icon(
                        Icons.arrow_forward_rounded,
                        color: Colors.white,
                      ),
                      label: const Text(
                        'Siguiente: Ir a Rondas y Pagos',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _kVerdeOscuro,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextButton.icon(
                    onPressed: _confirmarReiniciarSorteo,
                    icon: const Icon(
                      Icons.restart_alt_rounded,
                      size: 18,
                      color: _kSlateMuted,
                    ),
                    label: const Text(
                      'Volver a sortear desde cero',
                      style: TextStyle(color: _kSlateMuted, fontSize: 12),
                    ),
                  ),
                ],
              ],
            ),
          )
        else if (_modoSorteo == 'ruleta')
          _buildWidgetRuletaEnVivo(pendientes, turnosDisponibles)
        else if (_modoSorteo == 'fichas')
          _buildWidgetFichasOcultas(pendientes)
        else if (_modoSorteo == 'random')
          _buildWidgetSorteoRapidoRandom(pendientes, turnosDisponibles)
        else
          _buildWidgetInstruccionManual(),

        const SizedBox(height: 18),

        // Tabla en tiempo real de los turnos y sus fechas
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Flexible(
              child: Text(
                'Tabla de Turnos y Fechas de Recojo',
                style: TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w800,
                  color: _kSlateDark,
                ),
              ),
            ),
            if (_participantesConTurno.isNotEmpty && widget.puedeEditar)
              TextButton.icon(
                onPressed: _confirmarReiniciarSorteo,
                icon: const Icon(
                  Icons.restart_alt_rounded,
                  size: 18,
                  color: Colors.red,
                ),
                label: const Text(
                  'Reiniciar',
                  style: TextStyle(
                    fontSize: 13.5,
                    color: Colors.red,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        ...List.generate(_participantes.length, (i) {
          final numTurno = i + 1;
          final asignado = _participantes
              .where(
                (p) => ((p['numero_turno'] as num?)?.toInt() ?? 0) == numTurno,
              )
              .firstOrNull;
          final fechas = i < _fechasProyectadas.length
              ? _fechasProyectadas[i]
              : null;
          final fPago = fechas != null
              ? _formatearFechaConDia(fechas['fecha_limite_pago']!)
              : '—';
          final fRecojo = fechas != null
              ? _formatearFechaConDia(fechas['fecha_entrega_programada']!)
              : '—';

          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: asignado != null
                    ? _kVerdeOscuro.withValues(alpha: 0.4)
                    : const Color(0xFFE2E8F0),
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: asignado != null
                        ? _kVerdeOscuro
                        : const Color(0xFFF1F5F9),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '#$numTurno',
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 16.5,
                      color: asignado != null ? Colors.white : _kSlateMuted,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        asignado != null
                            ? (asignado['conductor_nombre']?.toString() ?? '')
                            : 'Esperando sorteo...',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                          color: asignado != null ? _kSlateDark : _kSlateMuted,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Pagan hasta: $fPago',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: _kSlateMuted,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Recoge el pozo: $fRecojo',
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                          color: _kVerdeOscuro,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.puedeEditar &&
                    _modoSorteo == 'manual' &&
                    asignado != null)
                  IconButton(
                    icon: const Icon(
                      Icons.swap_vert_rounded,
                      color: _kVerdeOscuro,
                    ),
                    onPressed: () => _dialogoAsignarTurnoManual(asignado),
                  ),
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _buildBotonModoSorteo({
    required String keyModo,
    required IconData icono,
    required String titulo,
  }) {
    final sel = _modoSorteo == keyModo;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _modoSorteo = keyModo),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
          decoration: BoxDecoration(
            color: sel ? _kVerdeOscuro : const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: sel ? _kVerdeOscuro : const Color(0xFFCBD5E1),
            ),
          ),
          child: Column(
            children: [
              Icon(icono, size: 20, color: sel ? Colors.white : _kVerdeOscuro),
              const SizedBox(height: 4),
              Text(
                titulo,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: sel ? Colors.white : _kSlateDark,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSelectorConductorPendiente({
    required List<Map<String, dynamic>> pendientes,
    required Map<String, dynamic>? choferActual,
    required String etiqueta,
    bool bloqueado = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: _kMintBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _kVerdeOscuro.withValues(alpha: 0.25),
            ),
          ),
          child: Row(
            children: [
              if (choferActual != null) ...[
                AvatarConductor(
                  nombre: choferActual['conductor_nombre']?.toString() ?? '',
                  foto: choferActual['conductor_foto']?.toString(),
                  radio: 20,
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      etiqueta,
                      style: const TextStyle(
                        fontSize: 11,
                        color: _kVerdeOscuro,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      choferActual?['conductor_nombre']?.toString() ??
                          'Selecciona conductor',
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                        color: _kSlateDark,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (pendientes.length > 1) ...[
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: pendientes.map((p) {
                final idP = p['id_participante'].toString();
                final sel = idP == choferActual?['id_participante'].toString();
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(
                      p['conductor_nombre']?.toString().split(' ').first ?? '',
                    ),
                    selected: sel,
                    selectedColor: _kVerdeOscuro,
                    labelStyle: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: sel ? Colors.white : _kSlateDark,
                    ),
                    onSelected: bloqueado
                        ? null
                        : (_) => setState(
                              () => _idParticipanteEligiendoFicha = idP,
                            ),
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ],
    );
  }

  // WIDGET DE LA RULETA VISUAL ANIMADA (MUESTRA TURNOS DISPONIBLES 1, 2, 3...)
  Widget _buildWidgetRuletaEnVivo(
    List<Map<String, dynamic>> candidatos,
    List<int> turnosDisponibles,
  ) {
    final choferActual = _participanteActivoSorteo ?? candidatos.firstOrNull;
    final nombreCompleto =
        choferActual?['conductor_nombre']?.toString() ?? 'Conductor';
    final primerNombre = nombreCompleto.trim().split(RegExp(r'\s+')).first;

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              color: _kMintBg,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              'QUEDAN ${turnosDisponibles.length} DE ${_participantes.length} TURNOS POR SORTEAR',
              style: const TextStyle(
                color: _kVerdeOscuro,
                fontWeight: FontWeight.w900,
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Cada conductor toca "Girar Ruleta" para sacar su turno',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: _kSlateMuted,
            ),
          ),
          const SizedBox(height: 14),

          // Flecha indicadora superior + Ruleta de turnos disponibles
          Stack(
            alignment: Alignment.topCenter,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: SizedBox(
                  width: 265,
                  height: 265,
                  child: CustomPaint(
                    painter: _RuletaSorteoPainter(
                      turnosDisponibles: turnosDisponibles,
                      anguloRotacion: _anguloActualRuleta,
                    ),
                  ),
                ),
              ),
              // Puntero superior fijo
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: const Color(0xFF10B981),
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2.5),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.25),
                      blurRadius: 6,
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.arrow_downward_rounded,
                  color: Colors.white,
                  size: 20,
                ),
              ),
            ],
          ),

          const SizedBox(height: 16),

          // Conductor en turno justo debajo de la ruleta
          _buildSelectorConductorPendiente(
            pendientes: candidatos,
            choferActual: choferActual,
            etiqueta: 'Conductor que gira la ruleta ahora:',
            bloqueado: _girandoRuleta,
          ),

          const SizedBox(height: 14),

          if (widget.puedeEditar)
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton.icon(
                onPressed: _girandoRuleta ? null : _girarRuleta,
                icon: Icon(
                  _girandoRuleta
                      ? Icons.autorenew_rounded
                      : Icons.casino_rounded,
                  color: Colors.white,
                ),
                label: Text(
                  _girandoRuleta
                      ? 'Girando la ruleta para $primerNombre...'
                      : (turnosDisponibles.length == 1
                            ? 'Asignar Último Turno (#${turnosDisponibles.first}) a $primerNombre'
                            : 'GIRAR RULETA · $primerNombre'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 14,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _kVerdeOscuro,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // WIDGET DE FICHAS OCULTAS (EL CHOFER TOCA SU PROPIA FICHA)
  Widget _buildWidgetFichasOcultas(List<Map<String, dynamic>> pendientes) {
    final mapaPorTurno = <int, Map<String, dynamic>>{};
    for (final p in _participantesConTurno) {
      mapaPorTurno[(p['numero_turno'] as num).toInt()] = p;
    }

    final choferActual = _participanteActivoSorteo;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildSelectorConductorPendiente(
            pendientes: pendientes,
            choferActual: choferActual,
            etiqueta: 'Conductor elegido al azar para destapar:',
          ),

          const SizedBox(height: 12),
          const Text(
            'Cada ficha oculta un turno mezclado al azar. Toca cualquiera (?) para descubrir el turno:',
            style: TextStyle(fontSize: 12.5, color: _kSlateMuted),
          ),
          const SizedBox(height: 12),

          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _participantes.length,
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
              childAspectRatio: 1.05,
            ),
            itemBuilder: (ctx, idx) {
              final numDescubierto = _turnoPorSlotFicha[idx];
              final yaAbierta = numDescubierto != null;
              final dueno = yaAbierta ? mapaPorTurno[numDescubierto] : null;

              return InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: (!widget.puedeEditar || yaAbierta)
                    ? null
                    : () => _destaparFichaOculta(idx),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 280),
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    gradient: yaAbierta
                        ? null
                        : const LinearGradient(
                            colors: [_kVerdeOscuro, _kVerdeMedio],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                    color: yaAbierta ? _kMintBg : null,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: yaAbierta ? _kVerdeOscuro : _kVerdeClaro,
                      width: 1.5,
                    ),
                  ),
                  child: yaAbierta
                      ? Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              'TURNO #$numDescubierto',
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w900,
                                color: _kVerdeOscuro,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              dueno?['conductor_nombre']?.toString() ?? '',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: _kSlateDark,
                              ),
                            ),
                          ],
                        )
                      : Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.18),
                                shape: BoxShape.circle,
                              ),
                              alignment: Alignment.center,
                              child: const Text(
                                '?',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 20,
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'Sorpresa',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const Text(
                              'Tocar al azar',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 10,
                              ),
                            ),
                          ],
                        ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildWidgetSorteoRapidoRandom(
    List<Map<String, dynamic>> pendientes,
    List<int> turnosDisponibles,
  ) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0xFFE2E8F0)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          Container(
            width: 58,
            height: 58,
            decoration: const BoxDecoration(
              color: _kMintBg,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.shuffle_rounded,
              color: _kVerdeOscuro,
              size: 30,
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'Sorteo Rápido Automático',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16.5,
              fontWeight: FontWeight.w900,
              color: _kSlateDark,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'La app mezclará al azar los ${turnosDisponibles.length} turno(s) disponibles entre los ${pendientes.length} conductor(es) pendientes con un solo toque.',
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13,
              color: _kSlateMuted,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 16),
          if (widget.puedeEditar)
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton.icon(
                onPressed: _sorteandoTodo ? null : _sortearTodosAleatoriamente,
                icon: Icon(
                  _sorteandoTodo
                      ? Icons.autorenew_rounded
                      : Icons.auto_awesome_rounded,
                  color: Colors.white,
                ),
                label: Text(
                  _sorteandoTodo
                      ? 'Sorteando turnos al azar...'
                      : 'ELEGIR ALEATORIAMENTE TODO',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 14.5,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _kVerdeOscuro,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildWidgetInstruccionManual() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Registro de Sorteo Físico (Papelitos en Asamblea)',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 14,
              color: _kSlateDark,
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Toca sobre cada conductor para anotar el número de turno que sacó en la reunión:',
            style: TextStyle(fontSize: 12, color: _kSlateMuted),
          ),
          const SizedBox(height: 10),
          ..._participantes.map((p) {
            final t = (p['numero_turno'] as num?)?.toInt() ?? 0;
            return ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: AvatarConductor(
                nombre: p['conductor_nombre']?.toString() ?? '',
                foto: p['conductor_foto']?.toString(),
                radio: 18,
              ),
              title: Text(
                p['conductor_nombre']?.toString() ?? '',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                ),
              ),
              subtitle: Text('CI: ${p['conductor_ci']}'),
              trailing: OutlinedButton(
                onPressed: widget.puedeEditar
                    ? () => _dialogoAsignarTurnoManual(p)
                    : null,
                style: OutlinedButton.styleFrom(
                  foregroundColor: _kVerdeOscuro,
                  side: const BorderSide(color: _kVerdeOscuro),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                child: Text(
                  t > 0 ? 'Turno #$t' : 'Elegir #',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  // LISTA DE TURNOS CUANDO EL SORTEO YA ESTÁ CONFIRMADO Y BLOQUEADO
  Widget _buildListaTurnosConfirmados() {
    final mapaRondaPorTurno = <int, Map<String, dynamic>>{};
    for (final r in _rondas) {
      final n = (r['numero_ronda'] as num?)?.toInt() ?? 0;
      if (n > 0) mapaRondaPorTurno[n] = r;
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 30),
      children: [
        // (Se quitó el banner "Acta de Sorteo Confirmada y Bloqueada" para mantener la lista más limpia)
        ..._participantes.asMap().entries.map((entry) {
          final i = entry.key;
          final p = entry.value;
          final turno = (p['numero_turno'] as num?)?.toInt() ?? (i + 1);
          final ronda = mapaRondaPorTurno[turno];
          final entregada =
              (ronda?['estado']?.toString().toLowerCase() ?? '') == 'entregada';
          // Si la ronda no fue entregada y ya está dentro de su semana de cobro/entrega,
          // es el turno actual ("EN PROCESO"); los turnos futuros quedan como "PROGRAMADO".
          final enProceso =
              !entregada && ronda != null && !_esRondaFuturaBloqueada(ronda);

          final fechas = (turno >= 1 && turno <= _fechasProyectadas.length)
              ? _fechasProyectadas[turno - 1]
              : null;
          final fPago = ronda != null
              ? _formatearIsoConDia(ronda['fecha_limite']?.toString())
              : (fechas != null
                    ? _formatearFechaConDia(fechas['fecha_limite_pago']!)
                    : '—');
          final fRecojo = ronda != null
              ? _formatearIsoConDia(
                  ronda['fecha_entrega_programada']?.toString() ??
                      ronda['fecha_limite']?.toString(),
                )
              : (fechas != null
                    ? _formatearFechaConDia(fechas['fecha_entrega_programada']!)
                    : '—');

          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: entregada
                    ? _kVerdeOscuro.withValues(alpha: 0.45)
                    : (enProceso
                          ? const Color(0xFFF59E0B)
                          : const Color(0xFFE2E8F0)),
                width: enProceso ? 1.4 : 1.0,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: entregada
                        ? _kVerdeOscuro
                        : (enProceso ? const Color(0xFFFEF3C7) : _kMintBg),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '#$turno',
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 15,
                      color: entregada
                          ? Colors.white
                          : (enProceso
                                ? const Color(0xFFB45309)
                                : _kVerdeOscuro),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p['conductor_nombre']?.toString() ?? '',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14.5,
                          color: _kSlateDark,
                        ),
                      ),
                      Text(
                        'CI: ${p['conductor_ci']} · Interno #${p['conductor_interno'] ?? '—'}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: _kSlateMuted,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Pagan cuota hasta: $fPago',
                        style: const TextStyle(
                          fontSize: 11,
                          color: _kSlateMuted,
                        ),
                      ),
                      Text(
                        'Fecha de entrega: $fRecojo',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: _kVerdeOscuro,
                        ),
                      ),
                    ],
                  ),
                ),
                // Etiqueta dinámica: ENTREGADO (verde), EN PROCESO (ámbar si es su semana) o PROGRAMADO (gris)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: entregada
                        ? _kMintBg
                        : (enProceso
                              ? const Color(0xFFFEF3C7)
                              : const Color(0xFFF1F5F9)),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    entregada
                        ? 'ENTREGADO'
                        : (enProceso ? 'EN PROCESO' : 'PROGRAMADO'),
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: entregada
                          ? _kVerdeOscuro
                          : (enProceso
                                ? const Color(0xFFB45309)
                                : _kSlateMuted),
                    ),
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  // ===========================================================================
  // PESTAÑA 2: RONDAS, DOBLE CALENDARIO, COBROS Y ENTREGA DEL POZO
  // ===========================================================================
  Widget _buildTabRondasYPagos() {
    if (!_sorteoConfirmado || _rondas.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: const BoxDecoration(
                  color: _kMintBg,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.casino_rounded,
                  size: 38,
                  color: _kVerdeOscuro,
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Primero realiza el Sorteo de Turnos',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: _kSlateDark,
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Una vez que sortees los turnos con la Ruleta o las Fichas Ocultas y confirmes el acta, se activarán todas las rondas con sus fechas de pago y de entrega.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: _kSlateMuted),
              ),
              const SizedBox(height: 18),
              ElevatedButton.icon(
                onPressed: () => _tabController.animateTo(0),
                icon: const Icon(Icons.casino_rounded, color: Colors.white),
                label: const Text(
                  'Ir a la Pestaña de Sorteo',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _kVerdeOscuro,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 30),
      itemCount: _rondas.length,
      itemBuilder: (ctx, i) => _buildCardRonda(_rondas[i]),
    );
  }

  Widget _buildCardRonda(Map<String, dynamic> r) {
    final nro = (r['numero_ronda'] as num?)?.toInt() ?? 1;
    final estado = r['estado']?.toString().toLowerCase() ?? 'pendiente';
    final isEntregada = estado == 'entregada';
    // Determina si la ronda todavía está lejos de su fecha (fuera de su semana de cobro)
    final isBloqueada = _esRondaFuturaBloqueada(r);
    final fechaHab = _fechaHabilitacionRonda(r);
    final fHabStr = fechaHab != null ? _formatearFechaConDia(fechaHab) : '';

    final total = (r['monto_total'] as num?)?.toDouble() ?? 0.0;
    final recaudado = (r['total_recaudado'] as num?)?.toDouble() ?? 0.0;
    final pagados = (r['aportes_pagados'] as num?)?.toInt() ?? 0;
    final totalAportes = (r['total_aportes_esperados'] as num?)?.toInt() ?? 0;
    final pozoCompleto = total > 0 && recaudado >= (total - 0.01);
    // Solo se habilita entregar el pozo cuando el 100% de los participantes ya pagó su aporte
    final todosPagaron =
        totalAportes > 0 && pagados >= totalAportes && pozoCompleto;

    final fPagoStr = _formatearIsoConDia(r['fecha_limite']?.toString());
    final fRecojoRaw = r['fecha_entrega_programada']?.toString();
    final fRecojoStr = (fRecojoRaw != null && fRecojoRaw.isNotEmpty)
        ? _formatearIsoConDia(fRecojoRaw)
        : (nro <= _fechasProyectadas.length
              ? _formatearFechaConDia(
                  _fechasProyectadas[nro - 1]['fecha_entrega_programada']!,
                )
              : fPagoStr);

    final double progreso = total > 0
        ? (recaudado / total).clamp(0.0, 1.0)
        : 0.0;

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        // Las rondas futuras bloqueadas se muestran en tono gris suave para distinguirlas de la ronda activa
        color: isBloqueada ? const Color(0xFFF1F5F9) : Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isEntregada
              ? _kVerdeOscuro.withValues(alpha: 0.45)
              : (isBloqueada
                    ? const Color(0xFFCBD5E1)
                    : const Color(0xFFE2E8F0)),
          width: 1.2,
        ),
        boxShadow: isBloqueada
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.03),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Cabecera de la ronda
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: isBloqueada
                      ? const Color(0xFF94A3B8)
                      : _kVerdeOscuro,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'RONDA #$nro',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                    fontSize: 12,
                  ),
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: isEntregada
                      ? _kMintBg
                      : (isBloqueada
                            ? const Color(0xFFE2E8F0)
                            : (pozoCompleto
                                  ? const Color(0xFFDCFCE7)
                                  : const Color(0xFFFEF3C7))),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isBloqueada) ...[
                      const Icon(
                        Icons.lock_clock_rounded,
                        size: 12,
                        color: Color(0xFF475569),
                      ),
                      const SizedBox(width: 4),
                    ],
                    Text(
                      isEntregada
                          ? 'ENTREGADO'
                          : (isBloqueada
                                ? 'PRÓXIMA'
                                : (pozoCompleto
                                      ? 'LISTO PARA ENTREGAR'
                                      : 'EN RECAUDACIÓN')),
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: isEntregada || (!isBloqueada && pozoCompleto)
                            ? _kVerdeOscuro
                            : (isBloqueada
                                  ? const Color(0xFF475569)
                                  : const Color(0xFFB45309)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 12),

          // Beneficiario que recoge el pozo (atenuado en gris si la ronda aún no inicia)
          Opacity(
            opacity: isBloqueada ? 0.65 : 1.0,
            child: Row(
              children: [
                AvatarConductor(
                  nombre: r['beneficiario_nombre']?.toString() ?? '',
                  foto: r['beneficiario_foto']?.toString(),
                  radio: 22,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Recoge en este turno:',
                        style: TextStyle(fontSize: 11, color: _kSlateMuted),
                      ),
                      Text(
                        r['beneficiario_nombre']?.toString() ?? '',
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 15,
                          color: isBloqueada
                              ? const Color(0xFF475569)
                              : _kSlateDark,
                        ),
                      ),
                      Text(
                        'CI: ${r['beneficiario_ci']} · Turno #$nro',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: _kSlateMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      formatearBs(total),
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 16,
                        color: isBloqueada
                            ? const Color(0xFF64748B)
                            : _kVerdeOscuro,
                      ),
                    ),
                    Text(
                      isBloqueada
                          ? 'En espera'
                          : 'Recaudado: ${formatearBs(recaudado)}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: isBloqueada ? _kSlateMuted : _kTeal,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // CAJA DOBLE DE FECHAS: DÍA DE PAGO VS. DÍA DE RECOJO
          Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: isBloqueada
                        ? const Color(0xFFE2E8F0).withValues(alpha: 0.55)
                        : const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isBloqueada
                          ? const Color(0xFFCBD5E1)
                          : const Color(0xFFE2E8F0),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.event_available_rounded,
                        size: 18,
                        color: _kSlateMuted,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              '1. Pagan cuota hasta:',
                              style: TextStyle(
                                fontSize: 10,
                                color: _kSlateMuted,
                              ),
                            ),
                            Text(
                              fPagoStr,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                color: isBloqueada
                                    ? const Color(0xFF475569)
                                    : _kSlateDark,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: isBloqueada
                        ? const Color(0xFFE2E8F0).withValues(alpha: 0.55)
                        : _kMintBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isBloqueada
                          ? const Color(0xFFCBD5E1)
                          : _kVerdeOscuro.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.redeem_rounded,
                        size: 18,
                        color: isBloqueada ? _kSlateMuted : _kVerdeOscuro,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isEntregada
                                  ? '2. Entregado el:'
                                  : '2. Fecha de entrega:',
                              style: TextStyle(
                                fontSize: 10,
                                color: isBloqueada
                                    ? _kSlateMuted
                                    : _kVerdeOscuro,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              isEntregada
                                  ? _formatearIsoConDia(
                                      r['fecha_entrega']?.toString(),
                                    )
                                  : fRecojoStr,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w900,
                                color: isBloqueada
                                    ? const Color(0xFF475569)
                                    : _kVerdeOscuro,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 12),

          // Si la ronda es futura (bloqueada), mostramos aviso gris en vez de la barra y botones activos
          if (isBloqueada) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: const Color(0xFFE2E8F0).withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFCBD5E1)),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.lock_outline_rounded,
                    size: 16,
                    color: Color(0xFF475569),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      fHabStr.isNotEmpty
                          ? 'Disponible a partir del $fHabStr'
                          : 'Aún no disponible hasta su fecha de pago',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF475569),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
            // Barra de progreso de aportes
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: progreso,
                minHeight: 6,
                backgroundColor: const Color(0xFFE2E8F0),
                valueColor: const AlwaysStoppedAnimation<Color>(_kVerdeOscuro),
              ),
            ),

            const SizedBox(height: 8),

            // Fila de progreso de aportes (separada de los botones para evitar overflow horizontal en pantallas angostas)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Aportes pagados: $pagados de $totalAportes',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: _kSlateMuted,
                  ),
                ),
                Text(
                  '${(progreso * 100).round()}%',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: _kVerdeOscuro,
                  ),
                ),
              ],
            ),

            const SizedBox(height: 10),

            // Botones de acción en fila propia con Expanded para distribuirse de forma uniforme sin desbordar
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => _abrirSheetAportesRonda(r),
                    icon: const Icon(Icons.checklist_rounded, size: 16),
                    label: Text(
                      widget.puedeEditar ? 'Cobrar / Ver' : 'Ver Aportes',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _kVerdeOscuro,
                      side: const BorderSide(color: _kVerdeOscuro),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 10,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ),
                if (!isEntregada && widget.puedeEditar) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    // Botón deshabilitado (en gris con candado) hasta que todos los participantes paguen al 100%
                    child: ElevatedButton.icon(
                      onPressed: todosPagaron
                          ? () => _confirmarEntregarPozoRonda(r)
                          : null,
                      icon: Icon(
                        todosPagaron
                            ? Icons.redeem_rounded
                            : Icons.lock_outline_rounded,
                        size: 16,
                        color: todosPagaron
                            ? Colors.white
                            : const Color(0xFF94A3B8),
                      ),
                      label: Text(
                        'Entregar',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: todosPagaron
                              ? Colors.white
                              : const Color(0xFF94A3B8),
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _kVerdeOscuro,
                        disabledBackgroundColor: const Color(0xFFE2E8F0),
                        disabledForegroundColor: const Color(0xFF94A3B8),
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 10,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ] else if (isEntregada) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextButton.icon(
                      onPressed: () => _mostrarActaEntregaPozo(r),
                      icon: const Icon(
                        Icons.receipt_long_rounded,
                        size: 16,
                        color: _kVerdeOscuro,
                      ),
                      label: const Text(
                        'Ver Acta',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: _kVerdeOscuro,
                        ),
                      ),
                      style: TextButton.styleFrom(
                        backgroundColor: _kMintBg,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 10,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// =============================================================================
// CUSTOM PAINTER: RULETA VISUAL DE SORTEO EN VIVO
// =============================================================================
class _RuletaSorteoPainter extends CustomPainter {
  final List<int> turnosDisponibles;
  final double anguloRotacion;

  _RuletaSorteoPainter({
    required this.turnosDisponibles,
    required this.anguloRotacion,
  });

  static const List<Color> _paleta = [
    Color(0xFFFFB5A7), // Coral pastel
    Color(0xFF93C5FD), // Azul cielo
    Color(0xFFFDE68A), // Amarillo sol
    Color(0xFFC4B5FD), // Lavanda
    Color(0xFFF9A8D4), // Rosa sakura
    Color(0xFF7DD3FC), // Celeste aqua
    Color(0xFFFDBA74), // Durazno
    Color(0xFFA5B4FC), // Lila suave
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 6;

    // Borde exterior verde claro
    final outerPaint = Paint()
      ..color = _kVerdeClaro
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5;
    canvas.drawCircle(center, radius + 2, outerPaint);

    if (turnosDisponibles.isEmpty) return;

    final n = turnosDisponibles.length;
    final sliceAngle = (2 * math.pi) / n;
    final rect = Rect.fromCircle(center: center, radius: radius);

    for (int i = 0; i < n; i++) {
      final numTurno = turnosDisponibles[i];
      final startAngle = anguloRotacion + i * sliceAngle;
      var colorIdx = i % _paleta.length;
      if (i == n - 1 && n > 1 && colorIdx == 0) {
        colorIdx = 2; // Evitar que el último gajo repita el color del primero
      }
      final paintSlice = Paint()
        ..color = _paleta[colorIdx]
        ..style = PaintingStyle.fill;

      if (n == 1) {
        canvas.drawCircle(center, radius, paintSlice);
      } else {
        canvas.drawArc(rect, startAngle, sliceAngle, true, paintSlice);

        final borderPaint = Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0;
        canvas.drawArc(rect, startAngle, sliceAngle, true, borderPaint);
      }

      final etiqueta = n <= 12 ? 'Turno $numTurno' : '#$numTurno';

      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(startAngle + sliceAngle / 2);

      final tp = TextPainter(
        text: TextSpan(
          text: etiqueta,
          style: TextStyle(
            color: _kSlateDark,
            fontSize: n > 14 ? 11 : (n > 8 ? 12.5 : 14),
            fontWeight: FontWeight.w900,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: radius * 0.62);

      // Posicionar el número hacia la zona media-exterior donde el gajo es más ancho
      final radialOffset = radius * 0.60 - tp.width / 2;
      tp.paint(canvas, Offset(math.max(radius * 0.30, radialOffset), -tp.height / 2));
      canvas.restore();
    }

    // Centro estético claro con acento verde claro
    canvas.drawCircle(center, 24, Paint()..color = Colors.white);
    canvas.drawCircle(center, 18, Paint()..color = _kVerdeClaro);
    canvas.drawCircle(center, 7, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(covariant _RuletaSorteoPainter oldDelegate) {
    if (oldDelegate.anguloRotacion != anguloRotacion ||
        oldDelegate.turnosDisponibles.length != turnosDisponibles.length) {
      return true;
    }
    for (int i = 0; i < turnosDisponibles.length; i++) {
      if (oldDelegate.turnosDisponibles[i] != turnosDisponibles[i]) {
        return true;
      }
    }
    return false;
  }
}

// =============================================================================
// BOTTOM SHEET DE APORTES DE UNA RONDA (COBRO RÁPIDO IN-SITU + RECIBO OFICIAL)
// =============================================================================
class _AportesRondaSheet extends StatefulWidget {
  final String idRonda;
  final String nroRonda;
  final String beneficiarioNombre;
  final String fechaLimitePago;
  final String fechaEntregaPozo;
  final double montoPozo;
  final bool puedeEditar;
  final VoidCallback onCambio;

  const _AportesRondaSheet({
    required this.idRonda,
    required this.nroRonda,
    required this.beneficiarioNombre,
    required this.fechaLimitePago,
    required this.fechaEntregaPozo,
    required this.montoPozo,
    required this.puedeEditar,
    required this.onCambio,
  });

  @override
  State<_AportesRondaSheet> createState() => _AportesRondaSheetState();
}

class _AportesRondaSheetState extends State<_AportesRondaSheet> {
  List<Map<String, dynamic>> _aportes = [];
  bool _cargando = true;
  String _filtroEstado = 'todos'; // 'todos' | 'pendientes' | 'pagados'

  bool _estaPagado(Map<String, dynamic> a) {
    final estado = a['estado']?.toString().toLowerCase() ?? 'pendiente';
    final saldo = (a['saldo'] as num?)?.toDouble() ?? 0.0;
    return estado == 'pagado' || saldo <= 0.001;
  }

  List<Map<String, dynamic>> get _aportesFiltrados {
    final lista = _aportes.where((a) {
      final pagado = _estaPagado(a);
      if (_filtroEstado == 'pendientes') return !pagado;
      if (_filtroEstado == 'pagados') return pagado;
      return true;
    }).toList();
    // Garantizar siempre: los que NO pagaron primero, los que ya pagaron abajo
    lista.sort((a, b) {
      final pa = _estaPagado(a) ? 1 : 0;
      final pb = _estaPagado(b) ? 1 : 0;
      if (pa != pb) return pa.compareTo(pb);
      final na = (a['conductor_interno'] as num?)?.toInt() ?? 9999;
      final nb = (b['conductor_interno'] as num?)?.toInt() ?? 9999;
      if (na != nb) return na.compareTo(nb);
      return (a['conductor_nombre']?.toString() ?? '')
          .compareTo(b['conductor_nombre']?.toString() ?? '');
    });
    return lista;
  }

  Widget _chipFiltroAportes(String valor, String etiqueta) {
    final activo = _filtroEstado == valor;
    return GestureDetector(
      onTap: () => setState(() => _filtroEstado = valor),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: activo ? _kVerdeOscuro : const Color(0xFFF1F5F9),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          etiqueta,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w800,
            color: activo ? Colors.white : _kSlateDark,
          ),
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    setState(() => _cargando = true);
    final lista = await EconomiaRepo.instance.aportesDeRonda(widget.idRonda);
    if (mounted) {
      setState(() {
        _aportes = lista;
        _cargando = false;
      });
    }
  }

  /// Abre el modal oficial `DialogoCobro` (con monto editable y selección Efectivo / Pago con QR,
  /// compatible también con pagos mixtos) para cobrar el aporte de esta ronda de Pasanaku.
  Future<void> _cobrarAporteDirecto(Map<String, dynamic> a) async {
    final montoCuota = (a['monto'] as num?)?.toDouble() ?? 0.0;
    final montoPagado = (a['monto_pagado'] as num?)?.toDouble() ?? 0.0;
    final saldo =
        (a['saldo'] as num?)?.toDouble() ??
        (montoCuota - montoPagado).clamp(0.0, double.infinity);
    final idCuota = a['id_cuota'].toString();
    final idTipoCuota = a['id_tipo_cuota']?.toString() ?? '';
    final nombreCuota =
        a['tipo_nombre']?.toString() ?? 'Pasanaku · Ronda #${widget.nroRonda}';

    final cobrado = await DialogoCobro.mostrar(
      context,
      conductor: {
        'id_conductor': a['id_conductor'],
        'conductor_nombre': a['conductor_nombre'] ?? 'Conductor',
        'conductor_ci': a['conductor_ci'] ?? '',
        'conductor_foto': a['conductor_foto'],
        'conductor_telefono': a['conductor_telefono'],
        'monto_total': montoCuota,
        'monto_pagado': montoPagado,
        'monto_falta': saldo,
      },
      idTipoCuota: idTipoCuota,
      cuotaNombre: nombreCuota,
      montoInicial: saldo,
      idCuotaEspecifica: idCuota,
      conceptoCuota: a['concepto']?.toString(),
      montoMaximo: saldo,
    );

    if (cobrado == true) {
      await _cargar();
      widget.onCambio();
    }
  }

  Future<void> _verReciboExistente(Map<String, dynamic> a) async {
    // Consultamos también el desglose Efectivo + QR por si el aporte se pagó de forma mixta
    final idCuota = a['id_cuota']?.toString() ?? '';
    final desglose = idCuota.isNotEmpty
        ? await EconomiaRepo.instance.obtenerDesgloseMetodosCuota(idCuota)
        : const {'efectivo': 0.0, 'qr': 0.0};
    if (!mounted) return;
    final datosRecibo = {
      'nro_recibo': a['ultimo_nro_recibo'] ?? 'REC-000000',
      'fecha': a['ultima_fecha_pago'] ?? a['fecha'] ?? '',
      'monto_pagado': a['monto_pagado'] ?? a['monto'] ?? 0.0,
      'monto': a['monto_pagado'] ?? a['monto'] ?? 0.0,
      'metodo': a['ultimo_metodo'] ?? 'efectivo',
      'observacion': a['ultima_observacion'],
      'tipo_nombre': a['tipo_nombre'] ?? 'Pasanaku',
      'concepto': a['concepto'] ?? 'Aporte Pasanaku',
      'conductor_nombre': a['conductor_nombre'] ?? '',
      'conductor_ci': a['conductor_ci'] ?? '',
      'total_cuota': a['monto'] ?? 0.0,
      'saldo_restante': a['saldo'] ?? 0.0,
      'desglose_efectivo': desglose['efectivo'] ?? 0.0,
      'desglose_qr': desglose['qr'] ?? 0.0,
    };
    DialogoReciboModal.mostrar(context, datosRecibo);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: MediaQuery.of(context).size.height * 0.80,
      decoration: const BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 42,
              height: 4,
              decoration: BoxDecoration(
                color: const Color(0xFFCBD5E1),
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Aportes Ronda #${widget.nroRonda}',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: _kSlateDark,
                      ),
                    ),
                    Text(
                      'Beneficiario: ${widget.beneficiarioNombre} · Pozo: ${formatearBs(widget.montoPozo)}',
                      style: const TextStyle(fontSize: 12, color: _kSlateMuted),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_rounded, color: _kSlateMuted),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: _kMintBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Pagan hasta: ${widget.fechaLimitePago}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: _kSlateDark,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      'Entrega pozo: ${widget.fechaEntregaPozo}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w900,
                        color: _kVerdeOscuro,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 16),
          if (!_cargando && _aportes.isNotEmpty) ...[
            Builder(
              builder: (_) {
                final totalPagados = _aportes.where(_estaPagado).length;
                final totalPendientes = _aportes.length - totalPagados;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _chipFiltroAportes('todos', 'Todos (${_aportes.length})'),
                        const SizedBox(width: 8),
                        _chipFiltroAportes(
                          'pendientes',
                          'Sin pagar ($totalPendientes)',
                        ),
                        const SizedBox(width: 8),
                        _chipFiltroAportes('pagados', 'Pagados ($totalPagados)'),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
          Expanded(
            child: _cargando
                ? const Center(
                    child: CircularProgressIndicator(color: _kVerdeOscuro),
                  )
                : Builder(
                    builder: (_) {
                      final visibles = _aportesFiltrados;
                      if (visibles.isEmpty) {
                        return Center(
                          child: Text(
                            _filtroEstado == 'pendientes'
                                ? '¡Todos los conductores ya pagaron esta ronda!'
                                : 'No hay registros en este filtro.',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: _kSlateMuted,
                            ),
                          ),
                        );
                      }
                      return ListView.builder(
                        itemCount: visibles.length,
                        itemBuilder: (ctx, i) {
                          final a = visibles[i];
                          final saldo = (a['saldo'] as num?)?.toDouble() ?? 0.0;
                          final isPagado = _estaPagado(a);

                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: isPagado
                              ? const Color(0xFFF0FDF4)
                              : const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: isPagado
                                ? const Color(0xFFBBF7D0)
                                : const Color(0xFFE2E8F0),
                          ),
                        ),
                        child: Row(
                          children: [
                            AvatarConductor(
                              nombre: a['conductor_nombre']?.toString() ?? '',
                              foto: a['conductor_foto']?.toString(),
                              radio: 19,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    a['conductor_nombre']?.toString() ?? '',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 13.5,
                                      color: _kSlateDark,
                                    ),
                                  ),
                                  Text(
                                    isPagado
                                        ? 'Aporte pagado (${formatearBs((a['monto'] as num?)?.toDouble() ?? 0)})'
                                        : (((a['monto_pagado'] as num?)?.toDouble() ?? 0.0) > 0.001
                                              ? 'Pagó: ${formatearBs((a['monto_pagado'] as num).toDouble())} · Falta: ${formatearBs(saldo)}'
                                              : 'Pendiente: ${formatearBs(saldo)}'),
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: isPagado
                                          ? _kVerdeOscuro
                                          : const Color(0xFFDC2626),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (isPagado)
                              OutlinedButton.icon(
                                onPressed: () => _verReciboExistente(a),
                                icon: const Icon(
                                  Icons.receipt_long_rounded,
                                  size: 15,
                                ),
                                label: const Text(
                                  'Recibo',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: _kVerdeOscuro,
                                  side: const BorderSide(color: _kVerdeOscuro),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                              )
                            else if (widget.puedeEditar)
                              ElevatedButton.icon(
                                onPressed: () => _cobrarAporteDirecto(a),
                                icon: const Icon(
                                  Icons.payments_rounded,
                                  size: 15,
                                  color: Colors.white,
                                ),
                                label: const Text(
                                  'Cobrar',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: _kVerdeOscuro,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 6,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                              )
                            else
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFEE2E2),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Text(
                                  'PENDIENTE',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFFB91C1C),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
