import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/formato_moneda.dart';
import '../../services/economia_repo.dart';
import '../../widgets/dashboard_icon.dart';
import 'dashboard_cuota_screen.dart';

const _kVerde = Color(0xFF02634C);
const _kTeal = Color(0xFF0D9488);
const _kFondo = Color(0xFFF8FAFC);
const _kTexto = Color(0xFF0F172A);
const _kTextoSuave = Color(0xFF64748B);
const _kAmbar = Color(0xFFD97706);
const _kRojo = Color(0xFFDC2626);
const _kAzul = Color(0xFF2563EB);
const _kVioleta = Color(0xFF7C3AED);
const _kRosa = Color(0xFFE11D48);

enum _Periodo { todo, hoy, mes, anio }

extension _PeriodoX on _Periodo {
  String get etiqueta {
    switch (this) {
      case _Periodo.hoy:
        return 'Hoy';
      case _Periodo.mes:
        return 'Mes';
      case _Periodo.anio:
        return 'Año';
      case _Periodo.todo:
        return 'Todo';
    }
  }

  DateTime? get desde {
    final ahora = DateTime.now();
    switch (this) {
      case _Periodo.hoy:
        return ahora;
      case _Periodo.mes:
        return DateTime(ahora.year, ahora.month, 1);
      case _Periodo.anio:
        return DateTime(ahora.year, 1, 1);
      case _Periodo.todo:
        return null;
    }
  }

  DateTime? get hasta => this == _Periodo.todo ? null : DateTime.now();
}

/// Dashboard avanzado de recaudación de cuotas.
///
/// Muestra: KPIs del período, estado de la cartera, evolución mensual,
/// recaudación por concepto y método de pago, estados de las cuotas,
/// top deudores y últimos pagos registrados.
class DashboardCuotasScreen extends StatefulWidget {
  const DashboardCuotasScreen({super.key});

  @override
  State<DashboardCuotasScreen> createState() => _DashboardCuotasScreenState();
}

class _DashboardCuotasScreenState extends State<DashboardCuotasScreen> {
  _Periodo _periodo = _Periodo.todo;
  Map<String, dynamic>? _data;
  bool _cargando = true;
  String? _error;
  bool _pagosExpandidos = false;

  @override
  void initState() {
    super.initState();
    _cargar();
  }

  Future<void> _cargar() async {
    if (mounted) {
      setState(() {
        _cargando = true;
        _error = null;
      });
    }
    try {
      final desde = _periodo.desde;
      final hasta = _periodo.hasta;
      final data = await EconomiaRepo.instance.dashboardCuotas(
        fechaDesde: desde == null ? null : _fecha(desde),
        fechaHasta: hasta == null ? null : _fecha(hasta),
      );
      if (!mounted) return;
      setState(() {
        _data = data;
        _cargando = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo cargar la información del dashboard.';
        _cargando = false;
      });
    }
  }

  String _fecha(DateTime d) {
    final mes = d.month.toString().padLeft(2, '0');
    final dia = d.day.toString().padLeft(2, '0');
    return '${d.year}-$mes-$dia';
  }

  double _num(dynamic valor) =>
      valor is num ? valor.toDouble() : double.tryParse('$valor') ?? 0.0;

  int _entero(dynamic valor) =>
      valor is num ? valor.toInt() : int.tryParse('$valor') ?? 0;

  List<Map<String, dynamic>> _lista(String clave) {
    final raw = _data?[clave];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final recaudado = _num(_data?['recaudado']);

    return Scaffold(
      backgroundColor: _kFondo,
      body: Column(
        children: [
          _buildHeader(recaudado),
          Expanded(
            child: RefreshIndicator(
              onRefresh: _cargar,
              color: _kVerde,
              child: _cargando
                  ? const _CargandoDashboard()
                  : _error != null
                  ? _buildError()
                  : _buildContenido(),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Encabezado
  // ---------------------------------------------------------------------------
  Widget _buildHeader(double recaudado) {
    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [_kVerde, _kTeal],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(28)),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 4, 16, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(
                      Icons.arrow_back_ios_new_rounded,
                      color: Colors.white,
                      size: 21,
                    ),
                    tooltip: 'Volver',
                  ),
                  const Expanded(
                    child: Text(
                      'Dashboard de Cuotas',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: _cargar,
                    icon: const Icon(
                      Icons.refresh_rounded,
                      color: Colors.white,
                      size: 22,
                    ),
                    tooltip: 'Actualizar',
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(left: 8, right: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Recaudado · ${_periodo.etiqueta.toLowerCase()}',
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.78),
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _bs(recaudado),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 32,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.8,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Cartera total ${_bs(_num(_data?['comprometido']))} · ${_entero(_data?['deudores'])} deudores',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.62),
                        fontSize: 10.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Contenido
  // ---------------------------------------------------------------------------
  Widget _buildContenido() {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(
        parent: ClampingScrollPhysics(),
      ),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
      children: [
        _buildPeriodos(),
        const SizedBox(height: 14),
        _buildKpis(),
        const SizedBox(height: 14),
        _buildCartera(),
        const SizedBox(height: 14),
        _buildSerieMensual(),
        const SizedBox(height: 14),
        _buildPorTipo(),
        const SizedBox(height: 14),
        _buildMetodos(),
        const SizedBox(height: 14),
        _buildEstados(),
        const SizedBox(height: 14),
        _buildDeudores(),
        const SizedBox(height: 14),
        _buildUltimosPagos(),
      ],
    );
  }

  Widget _buildPeriodos() {
    return Row(
      children: _Periodo.values.map((p) {
        final activo = p == _periodo;
        return Padding(
          padding: const EdgeInsets.only(right: 8),
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () {
              if (p == _periodo) return;
              setState(() => _periodo = p);
              _cargar();
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: activo ? _kVerde : Colors.white,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: activo ? _kVerde : const Color(0xFFE2E8F0),
                ),
                boxShadow: activo
                    ? [
                        BoxShadow(
                          color: _kVerde.withValues(alpha: 0.22),
                          blurRadius: 8,
                          offset: const Offset(0, 3),
                        ),
                      ]
                    : null,
              ),
              child: Text(
                p.etiqueta,
                style: TextStyle(
                  color: activo ? Colors.white : _kTextoSuave,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildKpis() {
    final kpis = <Widget>[
      _kpiCard(
        titulo: 'Recaudado',
        valor: _bs(_num(_data?['recaudado'])),
        detalle: _periodo.etiqueta.toLowerCase(),
        icono: Icons.payments_rounded,
        color: _kVerde,
        fondo: const Color(0xFFE7F5F0),
      ),
      _kpiCard(
        titulo: 'Recaudado hoy',
        valor: _bs(_num(_data?['recaudado_hoy'])),
        detalle: 'cobros del día',
        icono: Icons.today_rounded,
        color: _kTeal,
        fondo: const Color(0xFFE6FAF7),
      ),
      _kpiCard(
        titulo: 'Pagos registrados',
        valor: '${_entero(_data?['cantidad_pagos'])}',
        detalle: 'en el período',
        icono: Icons.receipt_long_rounded,
        color: _kAzul,
        fondo: const Color(0xFFEFF6FF),
      ),
      _kpiCard(
        titulo: 'Por cobrar',
        valor: _bs(_num(_data?['pendiente'])),
        detalle: 'cartera pendiente',
        icono: Icons.hourglass_bottom_rounded,
        color: _kAmbar,
        fondo: const Color(0xFFFFF7ED),
      ),
      _kpiCard(
        titulo: 'Deudores',
        valor: '${_entero(_data?['deudores'])}',
        detalle: 'conductores',
        icono: Icons.people_alt_rounded,
        color: _kRosa,
        fondo: const Color(0xFFFFF1F4),
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final ancho = (constraints.maxWidth - 10) / 2;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: kpis.map((w) => SizedBox(width: ancho, child: w)).toList(),
        );
      },
    );
  }

  Widget _kpiCard({
    required String titulo,
    required String valor,
    required String detalle,
    required IconData icono,
    required Color color,
    required Color fondo,
  }) {
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE9EEF5)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.025),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: fondo,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icono, color: color, size: 18),
          ),
          const SizedBox(height: 9),
          Text(
            valor,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: _kTexto,
              fontSize: 17,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 1),
          Text(
            titulo,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: _kTextoSuave,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          Text(
            detalle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 9.5),
          ),
        ],
      ),
    );
  }

  Widget _buildCartera() {
    final efectividad = _num(_data?['efectividad']).clamp(0.0, 100.0);
    final comprometido = _num(_data?['comprometido']);
    final pagado = _num(_data?['pagado']);
    final pendiente = _num(_data?['pendiente']);

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _tituloSeccion(
            icono: Icons.donut_large_rounded,
            titulo: 'Estado de la cartera',
            subtitulo: 'Total histórico de cuotas activas',
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                '${efectividad.toStringAsFixed(1)}%',
                style: const TextStyle(
                  color: _kVerde,
                  fontSize: 30,
                  fontWeight: FontWeight.w900,
                  letterSpacing: -0.8,
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: Text(
                  'cobrado',
                  style: TextStyle(
                    color: _kTextoSuave.withValues(alpha: 0.9),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: LinearProgressIndicator(
              value: efectividad / 100,
              minHeight: 11,
              backgroundColor: const Color(0xFFE2E8F0),
              valueColor: const AlwaysStoppedAnimation<Color>(_kVerde),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              _miniTotal('Comprometido', comprometido, const Color(0xFF334155)),
              const SizedBox(width: 10),
              _miniTotal('Cobrado', pagado, _kVerde),
              const SizedBox(width: 10),
              _miniTotal('Pendiente', pendiente, _kAmbar),
            ],
          ),
        ],
      ),
    );
  }

  Widget _miniTotal(String titulo, double valor, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.14)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              titulo,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              _bs(valor),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 12.5,
                fontWeight: FontWeight.w900,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSerieMensual() {
    final serie = _lista('serie_mensual');
    final hayDatos = serie.any((m) => _num(m['total']) > 0);

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _tituloSeccion(
            icono: Icons.bar_chart_rounded,
            titulo: 'Evolución mensual',
            subtitulo: 'Últimos 6 meses',
          ),
          const SizedBox(height: 12),
          if (!hayDatos)
            _vacio('Aún no hay pagos registrados en los últimos 6 meses.')
          else
            SizedBox(
              height: 190,
              width: double.infinity,
              child: CustomPaint(
                painter: _BarrasPainter(
                  datos: serie,
                  colorInicio: _kVerde,
                  colorFin: _kTeal,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Determina el ícono representativo según la categoría o nombre de la cuota.
  IconData _iconoPorConcepto(String categoria, String nombre) {
    final cat = categoria.toLowerCase();
    final nom = nombre.toLowerCase();
    if (cat == 'multa' || nom.contains('multa')) {
      return Icons.gavel_rounded;
    }
    if (cat == 'solidaria' || nom.contains('apoyo') || nom.contains('ayuda')) {
      return Icons.volunteer_activism_rounded;
    }
    if (cat == 'pasanaco' || nom.contains('pasanac') || nom.contains('pasanak')) {
      return Icons.savings_rounded;
    }
    if (cat == 'ahorro' || nom.contains('canast') || nom.contains('navid')) {
      return Icons.card_giftcard_rounded;
    }
    return Icons.payments_rounded;
  }

  /// Navega al Dashboard individual de la cuota seleccionada y recarga al volver.
  Future<void> _abrirDashboardCuotaIndividual(Map<String, dynamic> t) async {
    final idTipo = t['id_tipo_cuota']?.toString() ?? '';
    if (idTipo.isEmpty) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DashboardCuotaScreen(
          cuota: {
            'id_tipo_cuota': idTipo,
            'nombre': t['tipo_nombre']?.toString() ?? 'Cuota',
            'categoria': t['categoria']?.toString() ?? '',
            'descripcion': t['descripcion']?.toString() ?? '',
            'monto_sugerido': _num(t['monto_sugerido']),
          },
        ),
      ),
    );
    if (mounted) _cargar();
  }

  /// Sección "Recaudación por concepto": muestra cada cuota separada como su propia
  /// tarjeta-botón en columna para tocarla y abrir su Dashboard individual.
  Widget _buildPorTipo() {
    final tipos = _lista('por_tipo');
    final conMovimiento = tipos
        .where((t) => _num(t['recaudado']) > 0 || _num(t['pendiente']) > 0)
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Encabezado limpio fuera de la tarjeta para destacar la lista de botones separados
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              const DashboardIcon(size: 26),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Recaudación por concepto',
                      style: TextStyle(
                        color: _kTexto,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      'Toca una cuota para abrir su dashboard individual',
                      style: TextStyle(
                        color: _kTextoSuave,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (conMovimiento.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: _kVerde.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '${conMovimiento.length}',
                    style: const TextStyle(
                      color: _kVerde,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (conMovimiento.isEmpty)
          _card(child: _vacio('Sin movimientos en el período seleccionado.'))
        else
          ...conMovimiento.map(_botonConceptoCard),
      ],
    );
  }

  /// Tarjeta-botón individual de cada cuota dentro del Dashboard global.
  /// Al tocarla navega al Dashboard único de esa cuota (`DashboardCuotaScreen`).
  Widget _botonConceptoCard(Map<String, dynamic> t) {
    final recaudado = _num(t['recaudado']);
    final pendiente = _num(t['pendiente']);
    final total = recaudado + pendiente;
    final avance = total > 0 ? (recaudado / total).clamp(0.0, 1.0) : 0.0;
    final porcentaje = (avance * 100).round();
    final nombre = t['tipo_nombre']?.toString() ?? 'Concepto';
    final categoria = t['categoria']?.toString() ?? '';
    final pagos = _entero(t['pagos']);
    final completada = total > 0 && pendiente <= 0.01;
    final icono = _iconoPorConcepto(categoria, nombre);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: completada
              ? _kVerde.withValues(alpha: 0.35)
              : const Color(0xFFE2E8F0),
          width: 1.15,
        ),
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
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => _abrirDashboardCuotaIndividual(t),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    // Ícono de categoría en círculo suave
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE6F4F0),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(icono, color: _kVerde, size: 20),
                    ),
                    const SizedBox(width: 12),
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
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Pendiente ${_bs(pendiente)} · $pagos pago(s)',
                            style: const TextStyle(
                              color: _kTextoSuave,
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          _bs(recaudado),
                          style: const TextStyle(
                            color: _kVerde,
                            fontSize: 14,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Dashboard',
                              style: TextStyle(
                                color: _kVerde.withValues(alpha: 0.85),
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const Icon(
                              Icons.chevron_right_rounded,
                              size: 15,
                              color: _kVerde,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: avance,
                          minHeight: 6.5,
                          backgroundColor: const Color(0xFFEEF2F7),
                          valueColor: AlwaysStoppedAnimation<Color>(
                            completada ? const Color(0xFF059669) : _kVerde,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '$porcentaje%',
                      style: TextStyle(
                        color: completada ? const Color(0xFF059669) : _kTextoSuave,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Métodos de pago en el Dashboard global (totales individuales Efectivo vs QR)
  Widget _buildMetodos() {
    final metodos = _lista(
      'por_metodo',
    ).where((m) => _num(m['total']) > 0).toList();
    final total = metodos.fold<double>(0, (s, m) => s + _num(m['total']));

    // Extraemos el total exacto en Bolivianos y cantidad de conductores por método
    double totalEfectivo = 0.0;
    int personasEfectivo = 0;
    double totalQr = 0.0;
    int personasQr = 0;
    for (final m in metodos) {
      final key = (m['metodo']?.toString() ?? '').toLowerCase();
      if (key.contains('qr')) {
        totalQr += _num(m['total']);
        personasQr += ((m['personas'] ?? m['pagos']) as num?)?.toInt() ?? 0;
      } else {
        totalEfectivo += _num(m['total']);
        personasEfectivo +=
            ((m['personas'] ?? m['pagos']) as num?)?.toInt() ?? 0;
      }
    }

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _tituloSeccion(
            icono: Icons.account_balance_wallet_rounded,
            titulo: 'Métodos de pago (Efectivo vs QR)',
            subtitulo:
                'Dinero recaudado en caja y QR · ${_periodo.etiqueta.toLowerCase()}',
          ),
          const SizedBox(height: 14),
          // Tarjetas individuales con el dinero exacto en Efectivo y por QR
          Row(
            children: [
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFECFDF5),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFA7F3D0)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(
                            Icons.payments_rounded,
                            size: 16,
                            color: Color(0xFF059669),
                          ),
                          SizedBox(width: 6),
                          Text(
                            'Efectivo',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF065F46),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        formatearBs(totalEfectivo),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                          color: Color(0xFF059669),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$personasEfectivo conductor(es)',
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: Color(0xFF047857),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFBFDBFE)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(
                            Icons.qr_code_2_rounded,
                            size: 16,
                            color: Color(0xFF2563EB),
                          ),
                          SizedBox(width: 6),
                          Text(
                            'Pago con QR',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF1E40AF),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        formatearBs(totalQr),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                          color: Color(0xFF2563EB),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$personasQr conductor(es)',
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: Color(0xFF1D4ED8),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (metodos.isEmpty)
            _vacio('Sin pagos registrados en el período.')
          else
            Row(
              children: [
                SizedBox(
                  width: 118,
                  height: 118,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      CustomPaint(
                        size: const Size.square(118),
                        painter: _DonaPainter(
                          segmentos: metodos
                              .map(
                                (m) => _SegmentoDona(
                                  valor: _num(m['total']),
                                  color: _colorMetodo(m['metodo']?.toString()),
                                ),
                              )
                              .toList(),
                        ),
                      ),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _compacto(total),
                            style: const TextStyle(
                              color: _kTexto,
                              fontSize: 15,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const Text(
                            'total',
                            style: TextStyle(color: _kTextoSuave, fontSize: 9),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    children: metodos.map((m) {
                      final valor = _num(m['total']);
                      final porcentaje = total > 0
                          ? (valor / total) * 100
                          : 0.0;
                      final metodo = m['metodo']?.toString() ?? 'otro';
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 9),
                        child: Row(
                          children: [
                            Container(
                              width: 9,
                              height: 9,
                              decoration: BoxDecoration(
                                color: _colorMetodo(metodo),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                '${_nombreMetodo(metodo)} · ${formatearBs(valor)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: _kTexto,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Text(
                              '${porcentaje.toStringAsFixed(0)}%',
                              style: const TextStyle(
                                color: _kTextoSuave,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
          // Franja inferior con la suma total exacta recaudada (Efectivo + QR)
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: const Color(0xFFF0FDF4),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: _kVerde.withValues(alpha: 0.25)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.summarize_rounded, size: 18, color: _kVerde),
                    SizedBox(width: 8),
                    Text(
                      'Total recaudado',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: _kTexto,
                      ),
                    ),
                  ],
                ),
                Text(
                  formatearBs(total),
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    color: _kVerde,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEstados() {
    final estados = _data?['estados_cuotas'];
    final completadas = estados is Map ? _entero(estados['completadas']) : 0;
    final enCobro = estados is Map ? _entero(estados['en_cobro']) : 0;
    final pendientes = estados is Map ? _entero(estados['pendientes']) : 0;
    final total = completadas + enCobro + pendientes;

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _tituloSeccion(
            icono: Icons.inventory_2_rounded,
            titulo: 'Cuotas por estado',
            subtitulo: 'Conceptos de cuota activos',
          ),
          const SizedBox(height: 13),
          Row(
            children: [
              _miniEstado('Completadas', completadas, _kVerde),
              const SizedBox(width: 8),
              _miniEstado('En cobro', enCobro, _kAmbar),
              const SizedBox(width: 8),
              _miniEstado('Pendientes', pendientes, _kAzul),
            ],
          ),
          if (total > 0) ...[
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                height: 9,
                child: Row(
                  children: [
                    if (completadas > 0)
                      Expanded(
                        flex: completadas,
                        child: Container(color: _kVerde),
                      ),
                    if (enCobro > 0)
                      Expanded(
                        flex: enCobro,
                        child: Container(color: _kAmbar),
                      ),
                    if (pendientes > 0)
                      Expanded(
                        flex: pendientes,
                        child: Container(color: _kAzul),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _miniEstado(String titulo, int valor, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.15)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$valor',
              style: TextStyle(
                color: color,
                fontSize: 18,
                fontWeight: FontWeight.w900,
              ),
            ),
            Text(
              titulo,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color.withValues(alpha: 0.85),
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDeudores() {
    final deudores = _lista('top_deudores');

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _tituloSeccion(
            icono: Icons.groups_rounded,
            titulo: 'Top deudores',
            subtitulo: 'Mayor saldo vencido y de hoy',
          ),
          const SizedBox(height: 10),
          if (deudores.isEmpty)
            _vacio('Sin deudas pendientes. ¡Todo al día!')
          else
            ...deudores.map((d) {
              final nombre = d['conductor_nombre']?.toString() ?? 'Conductor';
              final deuda = _num(d['deuda_total']);
              final cuotas = _entero(d['cantidad_cuotas']);
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 18,
                      backgroundColor: _kRosa.withValues(alpha: 0.12),
                      child: Text(
                        _inicial(nombre),
                        style: const TextStyle(
                          color: _kRosa,
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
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
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            '$cuotas cuota(s) vencida(s) o de hoy',
                            style: const TextStyle(
                              color: _kTextoSuave,
                              fontSize: 9.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _bs(deuda),
                      style: const TextStyle(
                        color: _kRojo,
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildUltimosPagos() {
    final pagos = _lista('ultimos_pagos');
    final visibles = _pagosExpandidos ? pagos : pagos.take(5).toList();

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _tituloSeccion(
            icono: Icons.history_rounded,
            titulo: 'Pagos del período',
            subtitulo: '${pagos.length} movimiento(s) encontrados',
          ),
          const SizedBox(height: 10),
          if (pagos.isEmpty)
            _vacio('Aún no hay pagos en el período seleccionado.')
          else ...[
            ...visibles.map((p) {
              final nombre = p['conductor_nombre']?.toString() ?? 'Conductor';
              final concepto = p['concepto']?.toString() ?? 'Cuota';
              final monto = _num(p['monto']);
              final metodo = p['metodo']?.toString() ?? 'efectivo';
              final fecha = _fechaLinda(p['fecha']?.toString());
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: _colorMetodo(metodo).withValues(alpha: 0.11),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        _iconoMetodo(metodo),
                        color: _colorMetodo(metodo),
                        size: 17,
                      ),
                    ),
                    const SizedBox(width: 10),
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
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            '$concepto · $fecha · ${_nombreMetodo(metodo)}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: _kTextoSuave,
                              fontSize: 9.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _bs(monto),
                      style: const TextStyle(
                        color: _kVerde,
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              );
            }),
            if (pagos.length > 5)
              Center(
                child: TextButton.icon(
                  onPressed: () =>
                      setState(() => _pagosExpandidos = !_pagosExpandidos),
                  icon: Icon(
                    _pagosExpandidos
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 18,
                  ),
                  label: Text(
                    _pagosExpandidos
                        ? 'Ver menos'
                        : 'Ver todos (${pagos.length})',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  style: TextButton.styleFrom(foregroundColor: _kVerde),
                ),
              ),
          ],
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Auxiliares de UI
  // ---------------------------------------------------------------------------
  Widget _card({required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFE9EEF5)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.025),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: child,
    );
  }

  Widget _tituloSeccion({
    required IconData icono,
    required String titulo,
    required String subtitulo,
  }) {
    return Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: _kVerde.withValues(alpha: 0.09),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icono, color: _kVerde, size: 18),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                titulo,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: _kTexto,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Text(
                subtitulo,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: _kTextoSuave, fontSize: 9.5),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _vacio(String texto) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        texto,
        textAlign: TextAlign.center,
        style: const TextStyle(color: _kTextoSuave, fontSize: 11),
      ),
    );
  }

  Widget _buildError() {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(24),
      children: [
        const SizedBox(height: 60),
        const Icon(Icons.cloud_off_rounded, color: _kTextoSuave, size: 48),
        const SizedBox(height: 12),
        Text(
          _error ?? 'Ocurrió un error.',
          textAlign: TextAlign.center,
          style: const TextStyle(color: _kTextoSuave, fontSize: 13),
        ),
        const SizedBox(height: 16),
        Center(
          child: ElevatedButton.icon(
            onPressed: _cargar,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Reintentar'),
            style: ElevatedButton.styleFrom(
              backgroundColor: _kVerde,
              foregroundColor: Colors.white,
            ),
          ),
        ),
      ],
    );
  }
}

class _CargandoDashboard extends StatelessWidget {
  const _CargandoDashboard();

  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: const [
        SizedBox(height: 140),
        Center(child: CircularProgressIndicator(color: _kVerde)),
        SizedBox(height: 14),
        Center(
          child: Text(
            'Calculando recaudación...',
            style: TextStyle(color: _kTextoSuave, fontSize: 12),
          ),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Gráficos
// -----------------------------------------------------------------------------
class _BarrasPainter extends CustomPainter {
  _BarrasPainter({
    required this.datos,
    required this.colorInicio,
    required this.colorFin,
  });

  final List<Map<String, dynamic>> datos;
  final Color colorInicio;
  final Color colorFin;

  static const _meses = [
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

  @override
  void paint(Canvas canvas, Size size) {
    if (datos.isEmpty) return;

    final valores = datos
        .map((d) => (d['total'] as num?)?.toDouble() ?? 0.0)
        .toList();
    final maximo = valores.fold<double>(0, math.max);
    final n = datos.length;

    const arriba = 26.0;
    const abajo = 24.0;
    final alto = size.height - arriba - abajo;
    final anchoSlot = size.width / n;
    final anchoBarra = math.min(28.0, anchoSlot * 0.52);

    final gridPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.055)
      ..strokeWidth = 1;
    for (var i = 0; i <= 3; i++) {
      final y = arriba + alto * i / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    for (var i = 0; i < n; i++) {
      final valor = valores[i];
      final proporcion = maximo <= 0 ? 0.0 : valor / maximo;
      final altura = alto * proporcion;
      final x = anchoSlot * i + (anchoSlot - anchoBarra) / 2;
      final y = arriba + alto - altura;

      if (altura > 0.5) {
        final rect = Rect.fromLTWH(x, y, anchoBarra, altura);
        final paint = Paint()
          ..shader = LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [colorInicio, colorFin],
          ).createShader(rect);
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(7)),
          paint,
        );
      }

      if (valor > 0) {
        _texto(
          canvas,
          _compacto(valor),
          Offset(anchoSlot * i + anchoSlot / 2, math.max(0, y - 15)),
          const TextStyle(
            color: Color(0xFF334155),
            fontSize: 8.5,
            fontWeight: FontWeight.w700,
          ),
          anchoSlot,
        );
      }

      final mes = datos[i]['mes']?.toString() ?? '';
      final etiqueta = _etiquetaMes(mes, _meses);
      _texto(
        canvas,
        etiqueta,
        Offset(anchoSlot * i + anchoSlot / 2, size.height - abajo + 7),
        const TextStyle(color: Color(0xFF8A97A8), fontSize: 9),
        anchoSlot,
      );
    }
  }

  void _texto(
    Canvas canvas,
    String texto,
    Offset centro,
    TextStyle estilo,
    double anchoMaximo,
  ) {
    final tp = TextPainter(
      text: TextSpan(text: texto, style: estilo),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
    )..layout(maxWidth: anchoMaximo);
    tp.paint(canvas, Offset(centro.dx - tp.width / 2, centro.dy));
  }

  @override
  bool shouldRepaint(covariant _BarrasPainter oldDelegate) {
    return oldDelegate.datos != datos ||
        oldDelegate.colorInicio != colorInicio ||
        oldDelegate.colorFin != colorFin;
  }
}

class _SegmentoDona {
  const _SegmentoDona({required this.valor, required this.color});

  final double valor;
  final Color color;
}

class _DonaPainter extends CustomPainter {
  _DonaPainter({required this.segmentos});

  final List<_SegmentoDona> segmentos;

  @override
  void paint(Canvas canvas, Size size) {
    final total = segmentos.fold<double>(0, (s, e) => s + e.valor);
    if (total <= 0) return;

    final centro = size.center(Offset.zero);
    final radio = math.min(size.width, size.height) / 2 - 9;
    final rect = Rect.fromCircle(center: centro, radius: radio);

    var inicio = -math.pi / 2;
    const separacion = 0.05;

    for (final segmento in segmentos) {
      final barrido = (segmento.valor / total) * 2 * math.pi;
      if (barrido <= 0) continue;

      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 17
        ..strokeCap = StrokeCap.butt
        ..color = segmento.color;

      canvas.drawArc(
        rect,
        inicio + separacion / 2,
        math.max(0.01, barrido - separacion),
        false,
        paint,
      );
      inicio += barrido;
    }
  }

  @override
  bool shouldRepaint(covariant _DonaPainter oldDelegate) {
    return oldDelegate.segmentos != segmentos;
  }
}

// -----------------------------------------------------------------------------
// Formato
// -----------------------------------------------------------------------------
String _etiquetaMes(String clave, List<String> meses) {
  final partes = clave.split('-');
  if (partes.length < 2) return clave;
  final mes = int.tryParse(partes[1]);
  if (mes == null || mes < 1 || mes > 12) return clave;
  return meses[mes - 1];
}

String _compacto(double valor) {
  if (valor >= 1000000) {
    return '${(valor / 1000000).toStringAsFixed(1)}M';
  }
  if (valor >= 1000) {
    return '${(valor / 1000).toStringAsFixed(1)}k';
  }
  return valor.toStringAsFixed(0);
}

String _bs(double valor) {
  return FormatoMoneda.bs(valor);
}

String _fechaLinda(String? iso) {
  if (iso == null || iso.length < 10) return '';
  final partes = iso.substring(0, 10).split('-');
  if (partes.length != 3) return iso;
  return '${partes[2]}/${partes[1]}/${partes[0]}';
}

String _inicial(String nombre) {
  final limpio = nombre.trim();
  if (limpio.isEmpty) return '?';
  return limpio[0].toUpperCase();
}

Color _colorMetodo(String? metodo) {
  switch ((metodo ?? '').toLowerCase()) {
    case 'efectivo':
      return _kVerde;
    case 'qr':
      return _kAzul;
    case 'transferencia':
      return _kVioleta;
    default:
      return _kAmbar;
  }
}

IconData _iconoMetodo(String? metodo) {
  switch ((metodo ?? '').toLowerCase()) {
    case 'efectivo':
      return Icons.payments_rounded;
    case 'qr':
      return Icons.qr_code_rounded;
    case 'transferencia':
      return Icons.account_balance_rounded;
    default:
      return Icons.receipt_rounded;
  }
}

String _nombreMetodo(String? metodo) {
  switch ((metodo ?? '').toLowerCase()) {
    case 'efectivo':
      return 'Efectivo';
    case 'qr':
      return 'QR';
    case 'transferencia':
      return 'Transferencia';
    default:
      final m = (metodo ?? '').trim();
      if (m.isEmpty) return 'Otro';
      return m[0].toUpperCase() + m.substring(1);
  }
}
