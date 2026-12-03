import 'package:flutter/material.dart';
import '../../../core/formato_moneda.dart';

const _kVerdeOscuro = Color(0xFF02634C);
const _kGrisTexto = Color(0xFF64748B);
const _kGrisBorde = Color(0xFFE2E8F0);

/// Tarjeta de Cuota pensada para leerse "de un vistazo".
///
/// Estructura:
/// 1. Encabezado: ícono + nombre + etiqueta de tipo (Canastón, Pasanaku...) + fecha.
/// 2. Dos datos clave lado a lado: "Cada chofer paga" y "Recaudado".
/// 3. Barra de progreso con "X de Y choferes pagaron" y porcentaje.
/// 4. Franja inferior de estado con color y frase clara
///    (Atrasados / Cobrar hoy / Faltan N / Todos pagaron).
class CuotaCard extends StatelessWidget {
  final Map<String, dynamic> cuota;
  final int index;
  final VoidCallback onTap;

  const CuotaCard({
    super.key,
    required this.cuota,
    required this.index,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final nombre = cuota['nombre']?.toString() ?? 'Cuota';
    final montoSugerido = (cuota['monto_sugerido'] as num?)?.toDouble() ?? 0.0;
    final totalConductores = (cuota['total_conductores'] as num?)?.toInt() ?? 0;
    final cantPagados = (cuota['cant_pagados'] as num?)?.toInt() ?? 0;
    final totalMonto = (cuota['total_monto'] as num?)?.toDouble() ?? 0.0;
    final totalPagado = (cuota['total_pagado'] as num?)?.toDouble() ?? 0.0;
    final categoria = cuota['categoria']?.toString();
    final fechaRaw = cuota['fecha'] ?? cuota['created_at'];
    final fecha = _formatearFecha(fechaRaw);

    // Progreso por dinero si hay montos asignados; si no, por choferes.
    final progreso = totalMonto > 0.001
        ? (totalPagado / totalMonto).clamp(0.0, 1.0)
        : (totalConductores > 0
            ? (cantPagados / totalConductores).clamp(0.0, 1.0)
            : 0.0);
    final porcentaje = (progreso * 100).round();

    final esCompleta = (cantPagados >= totalConductores && totalConductores > 0) ||
        cuota['estado_calculado'] == 'completada';
    final catNorm = (categoria ?? '').toLowerCase().trim();
    final esProgramada = catNorm == 'canaston' || catNorm == 'pasanaco';
    final pendientesCobroHoy =
        (cuota['pendientes_cobro_hoy'] as num?)?.toInt() ?? 0;
    final pendientesAtrasados =
        (cuota['pendientes_atrasados'] as num?)?.toInt() ?? 0;
    final cobrarHoy = !esCompleta && esProgramada && pendientesCobroHoy > 0;
    final atrasados = !esCompleta && esProgramada && pendientesAtrasados > 0;
    final faltan = (totalConductores - cantPagados).clamp(0, totalConductores);

    final estado = _resolverEstado(
      esCompleta: esCompleta,
      cobrarHoy: cobrarHoy,
      atrasados: atrasados,
      pendientesHoy: pendientesCobroHoy,
      pendientesAtrasados: pendientesAtrasados,
      faltan: faltan,
    );

    final icono = _getIcono(nombre, categoria: categoria);
    final etiquetaTipo = _etiquetaCategoria(catNorm);

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: estado.borde, width: 1.2),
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
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 1. ENCABEZADO
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: const Color(0xFFE6F4F0),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(icono, color: _kVerdeOscuro, size: 23),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                nombre,
                                style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF0F172A),
                                  height: 1.2,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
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
                                      vertical: 2.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFE6F4F0),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      etiquetaTipo,
                                      style: const TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                        color: _kVerdeOscuro,
                                      ),
                                    ),
                                  ),
                                  if (fecha.isNotEmpty)
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(
                                          Icons.calendar_today_rounded,
                                          size: 11,
                                          color: _kGrisTexto,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          'Desde $fecha',
                                          style: const TextStyle(
                                            fontSize: 11.5,
                                            color: _kGrisTexto,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),

                    const SizedBox(height: 14),

                    // 2. DATOS CLAVE
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: IntrinsicHeight(
                        child: Row(
                          children: [
                            Expanded(
                              child: _dato(
                                titulo: 'Cada chofer paga',
                                valor: FormatoMoneda.bs(montoSugerido),
                              ),
                            ),
                            const VerticalDivider(
                              width: 20,
                              thickness: 1,
                              color: _kGrisBorde,
                            ),
                            Expanded(
                              child: _dato(
                                titulo: 'Recaudado',
                                valor: FormatoMoneda.bs(totalPagado),
                                extra: totalMonto > 0.001
                                    ? 'de ${FormatoMoneda.bs(totalMonto)}'
                                    : null,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 14),

                    // 3. PROGRESO
                    Row(
                      children: [
                        const Icon(
                          Icons.people_alt_rounded,
                          size: 15,
                          color: _kGrisTexto,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: '$cantPagados de $totalConductores',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFF0F172A),
                                  ),
                                ),
                                const TextSpan(text: ' choferes pagaron'),
                              ],
                            ),
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: _kGrisTexto,
                            ),
                          ),
                        ),
                        Text(
                          '$porcentaje%',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: estado.color,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 7),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: LinearProgressIndicator(
                        value: progreso,
                        minHeight: 7,
                        backgroundColor: const Color(0xFFEDF2F7),
                        color: esCompleta ? _kVerdeOscuro : estado.color,
                      ),
                    ),
                  ],
                ),
              ),

              // 4. FRANJA DE ESTADO
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                color: estado.fondo,
                child: Row(
                  children: [
                    Icon(estado.icono, size: 17, color: estado.color),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        estado.texto,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: estado.color,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Ver detalle',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: estado.color.withValues(alpha: 0.85),
                      ),
                    ),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: estado.color.withValues(alpha: 0.85),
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

  Widget _dato({required String titulo, required String valor, String? extra}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          titulo,
          style: const TextStyle(
            fontSize: 11.5,
            color: _kGrisTexto,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: valor,
                  style: const TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w900,
                    color: _kVerdeOscuro,
                  ),
                ),
                if (extra != null)
                  TextSpan(
                    text: ' $extra',
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: _kGrisTexto,
                    ),
                  ),
              ],
            ),
            maxLines: 1,
          ),
        ),
      ],
    );
  }

  static _EstadoCuota _resolverEstado({
    required bool esCompleta,
    required bool cobrarHoy,
    required bool atrasados,
    required int pendientesHoy,
    required int pendientesAtrasados,
    required int faltan,
  }) {
    String choferes(int n) => n == 1 ? '1 chofer' : '$n choferes';

    if (esCompleta) {
      return const _EstadoCuota(
        texto: 'Completa · todos pagaron',
        icono: Icons.check_circle_rounded,
        color: _kVerdeOscuro,
        fondo: Color(0xFFE6F4F0),
        borde: Color(0xFFBFE3D6),
      );
    }
    if (atrasados && cobrarHoy) {
      return _EstadoCuota(
        texto:
            '${choferes(pendientesAtrasados)} atrasados · hoy cobrar a $pendientesHoy',
        icono: Icons.warning_amber_rounded,
        color: const Color(0xFFDC2626),
        fondo: const Color(0xFFFEF2F2),
        borde: const Color(0xFFFECACA),
      );
    }
    if (atrasados) {
      return _EstadoCuota(
        texto: pendientesAtrasados == 1
            ? '1 chofer con pago atrasado'
            : '$pendientesAtrasados choferes con pago atrasado',
        icono: Icons.warning_amber_rounded,
        color: const Color(0xFFDC2626),
        fondo: const Color(0xFFFEF2F2),
        borde: const Color(0xFFFECACA),
      );
    }
    if (cobrarHoy) {
      return _EstadoCuota(
        texto: 'Hoy toca cobrar a ${choferes(pendientesHoy)}',
        icono: Icons.event_available_rounded,
        color: const Color(0xFFB45309),
        fondo: const Color(0xFFFFFBEB),
        borde: const Color(0xFFFDE68A),
      );
    }
    return _EstadoCuota(
      texto: faltan > 0
          ? 'En cobro · faltan ${choferes(faltan)}'
          : 'En cobro',
      icono: Icons.schedule_rounded,
      color: const Color(0xFF475569),
      fondo: const Color(0xFFF1F5F9),
      borde: _kGrisBorde,
    );
  }

  static String _etiquetaCategoria(String cat) {
    switch (cat) {
      case 'canaston':
        return 'Canastón';
      case 'pasanaco':
        return 'Pasanaku';
      case 'ayuda':
        return 'Apoyo económico';
      case 'multa':
        return 'Multa';
      case 'deporte':
        return 'Deporte';
      case '':
        return 'Cuota';
      default:
        return cat[0].toUpperCase() + cat.substring(1);
    }
  }

  static String _formatearFecha(dynamic raw) {
    if (raw == null) return '';
    final str = raw.toString().trim();
    if (str.isEmpty) return '';
    try {
      final dt = DateTime.parse(str);
      final dia = dt.day.toString().padLeft(2, '0');
      final mes = dt.month.toString().padLeft(2, '0');
      final anio = dt.year.toString();
      return '$dia/$mes/$anio';
    } catch (_) {
      if (str.length >= 10 && str.contains('-')) {
        final partes = str.substring(0, 10).split('-');
        if (partes.length == 3) {
          return '${partes[2]}/${partes[1]}/${partes[0]}';
        }
      }
      return str;
    }
  }

  static IconData _getIcono(String nombre, {String? categoria}) {
    final cat = (categoria ?? '').toLowerCase();
    final lower = nombre.toLowerCase();

    if (cat == 'ayuda' || lower.contains('apoyo') || lower.contains('solidaridad')) {
      return Icons.volunteer_activism_outlined;
    }
    if (cat == 'canaston' || lower.contains('canast') || lower.contains('ahorro')) {
      return Icons.card_giftcard_rounded;
    }
    if (cat == 'pasanaco' || lower.contains('pasanak')) {
      return Icons.autorenew_rounded;
    }
    if (cat == 'multa' ||
        lower.contains('multa') ||
        lower.contains('falta') ||
        lower.contains('sancion')) {
      return Icons.gavel_rounded;
    }
    if (cat == 'deporte' || lower.contains('deport') || lower.contains('campeonato')) {
      return Icons.sports_soccer_rounded;
    }
    if (lower.contains('mantenimiento') ||
        lower.contains('reparaci') ||
        lower.contains('taller')) {
      return Icons.build_rounded;
    }
    if (lower.contains('reuni') || lower.contains('asamblea')) {
      return Icons.groups_rounded;
    }
    return Icons.account_balance_wallet_rounded;
  }
}

class _EstadoCuota {
  final String texto;
  final IconData icono;
  final Color color;
  final Color fondo;
  final Color borde;

  const _EstadoCuota({
    required this.texto,
    required this.icono,
    required this.color,
    required this.fondo,
    required this.borde,
  });
}
