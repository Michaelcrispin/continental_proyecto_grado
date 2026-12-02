import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../core/formato_moneda.dart';
import '../../../services/economia_repo.dart';
import '../../../services/sesion_service.dart';
import '../../../widgets/app_snackbar.dart';
import '../../../widgets/avatar_conductor.dart';

/// Diálogo modal desacoplado para registrar cobro (completo o abono parcial)
/// a un chofer para una cuota determinada.
class DialogoCobro extends StatefulWidget {
  final Map<String, dynamic> conductor;
  final String idTipoCuota;
  final String cuotaNombre;
  final double? montoInicial;
  final String? idCuotaEspecifica;
  final String? conceptoCuota;

  /// Tope máximo permitido para el cobro. Si se cobra una cuota específica,
  /// debe ser el saldo de esa cuota (no el total de toda la serie).
  final double? montoMaximo;

  const DialogoCobro({
    super.key,
    required this.conductor,
    required this.idTipoCuota,
    required this.cuotaNombre,
    this.montoInicial,
    this.idCuotaEspecifica,
    this.conceptoCuota,
    this.montoMaximo,
  });

  static Future<bool?> mostrar(
    BuildContext context, {
    required Map<String, dynamic> conductor,
    required String idTipoCuota,
    required String cuotaNombre,
    double? montoInicial,
    String? idCuotaEspecifica,
    String? conceptoCuota,
    double? montoMaximo,
  }) async {
    final resultado = await showDialog<dynamic>(
      context: context,
      barrierDismissible: false,
      builder: (_) => DialogoCobro(
        conductor: conductor,
        idTipoCuota: idTipoCuota,
        cuotaNombre: cuotaNombre,
        montoInicial: montoInicial,
        idCuotaEspecifica: idCuotaEspecifica,
        conceptoCuota: conceptoCuota,
        montoMaximo: montoMaximo,
      ),
    );

    if (resultado is Map && context.mounted) {
      final mapaCobro = Map<String, dynamic>.from(resultado);
      await mostrarExito(
        context,
        monto: (mapaCobro['monto'] as num).toDouble(),
        metodo: mapaCobro['metodo']?.toString() ?? 'efectivo',
        conductorNombre:
            conductor['conductor_nombre']?.toString() ?? 'Conductor',
        conductorCi: conductor['conductor_ci']?.toString() ?? '',
        cuotaNombre: cuotaNombre,
        desgloseEfectivo:
            (mapaCobro['desglose_efectivo'] as num?)?.toDouble() ?? 0.0,
        desgloseQr: (mapaCobro['desglose_qr'] as num?)?.toDouble() ?? 0.0,
        saldoRestante:
            (mapaCobro['saldo_restante'] as num?)?.toDouble() ?? 0.0,
      );
      return true;
    }
    return false;
  }

  /// Modal de confirmación de "Cobro Realizado" elegante, amplio y moderno.
  /// Si la cuota se completó con pagos mixtos (Efectivo + QR), muestra ambos montos y su suma.
  static Future<void> mostrarExito(
    BuildContext context, {
    required double monto,
    required String metodo,
    required String conductorNombre,
    required String conductorCi,
    required String cuotaNombre,
    double desgloseEfectivo = 0.0,
    double desgloseQr = 0.0,
    double saldoRestante = 0.0,
  }) {
    final esPagoMixto = desgloseEfectivo > 0.001 && desgloseQr > 0.001;
    final sumaMixta = desgloseEfectivo + desgloseQr;
    final cuotaCompletada = saldoRestante <= 0.01;
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.white,
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 26, 22, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Icono verde grande con halo suave
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: const Color(0xFFD1FAE5),
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF10B981).withValues(alpha: 0.22),
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.check_circle_rounded,
                    color: Color(0xFF059669),
                    size: 42,
                  ),
                ),
                const SizedBox(height: 16),

                // Título Cobro Realizado
                const Text(
                  'Cobro Realizado',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF0F2B5B),
                    letterSpacing: -0.3,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),
                Text(
                  cuotaNombre,
                  style: const TextStyle(
                    fontSize: 13.5,
                    color: Color(0xFF64748B),
                    fontWeight: FontWeight.w500,
                  ),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 18),

                // Tarjeta grande y destacada del Monto
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    vertical: 16,
                    horizontal: 16,
                  ),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFFF0FDF4), Color(0xFFDCFCE7)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: const Color(0xFF86EFAC)),
                  ),
                  child: Column(
                    children: [
                      Text(
                        (esPagoMixto && cuotaCompletada)
                            ? 'TOTAL PAGADO (EFECTIVO + QR)'
                            : 'MONTO COBRADO',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF15803D),
                          letterSpacing: 0.8,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        formatearBs(
                          (esPagoMixto && cuotaCompletada) ? sumaMixta : monto,
                        ),
                        style: const TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w900,
                          color: Color(0xFF0F2B5B),
                          letterSpacing: -0.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // Tarjeta de detalles del cobro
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
                        children: [
                          const Icon(
                            Icons.person_rounded,
                            size: 18,
                            color: Color(0xFF64748B),
                          ),
                          const SizedBox(width: 8),
                          const Text(
                            'Conductor:',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Color(0xFF64748B),
                            ),
                          ),
                          const Spacer(),
                          Flexible(
                            child: Text(
                              conductorNombre,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF0F2B5B),
                              ),
                              textAlign: TextAlign.end,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      if (conductorCi.isNotEmpty) ...[
                        const Divider(height: 14, color: Color(0xFFEEF2F6)),
                        Row(
                          children: [
                            const Icon(
                              Icons.badge_outlined,
                              size: 18,
                              color: Color(0xFF64748B),
                            ),
                            const SizedBox(width: 8),
                            const Text(
                              'CI:',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: Color(0xFF64748B),
                              ),
                            ),
                            const Spacer(),
                            Text(
                              conductorCi,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF0F2B5B),
                              ),
                            ),
                          ],
                        ),
                      ],
                      const Divider(height: 14, color: Color(0xFFEEF2F6)),
                      Row(
                        children: [
                          Icon(
                            metodo == 'qr'
                                ? Icons.qr_code_2_rounded
                                : Icons.payments_outlined,
                            size: 18,
                            color: metodo == 'qr'
                                ? const Color(0xFF2563EB)
                                : const Color(0xFF059669),
                          ),
                          const SizedBox(width: 8),
                          const Text(
                            'Método:',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Color(0xFF64748B),
                            ),
                          ),
                          const Spacer(),
                          Text(
                            esPagoMixto
                                ? 'Mixto (Efectivo + QR)'
                                : (metodo == 'qr' ? 'Pago con QR' : 'Efectivo'),
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: esPagoMixto
                                  ? const Color(0xFF02634C)
                                  : (metodo == 'qr'
                                      ? const Color(0xFF2563EB)
                                      : const Color(0xFF059669)),
                            ),
                          ),
                        ],
                      ),
                      // Si hubo pago mixto (Efectivo + QR), mostramos el desglose y la suma
                      if (esPagoMixto) ...[
                        const Divider(height: 14, color: Color(0xFFEEF2F6)),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'Pagado en Efectivo:',
                              style: TextStyle(
                                fontSize: 12,
                                color: Color(0xFF64748B),
                              ),
                            ),
                            Text(
                              formatearBs(desgloseEfectivo),
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF059669),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'Pagado por QR:',
                              style: TextStyle(
                                fontSize: 12,
                                color: Color(0xFF64748B),
                              ),
                            ),
                            Text(
                              formatearBs(desgloseQr),
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF2563EB),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'Suma Total Pagada:',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF0F2B5B),
                              ),
                            ),
                            Text(
                              formatearBs(sumaMixta),
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w900,
                                color: Color(0xFF02634C),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 22),

                // Botón Aceptar a ancho completo
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF00B074),
                      foregroundColor: Colors.white,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text(
                      'Aceptar',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 15.5,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  State<DialogoCobro> createState() => _DialogoCobroState();
}

class _DialogoCobroState extends State<DialogoCobro> {
  late final TextEditingController _montoCtrl;
  String _metodo = 'efectivo';
  bool _procesando = false;
  String? _errorMonto;

  late double _total;
  late double _falta;
  late double _maximo;

  @override
  void initState() {
    super.initState();
    _total = (widget.conductor['monto_total'] as num?)?.toDouble() ?? 0.0;
    final pagado =
        (widget.conductor['monto_pagado'] as num?)?.toDouble() ?? 0.0;
    _falta =
        (widget.conductor['monto_falta'] as num?)?.toDouble() ??
        (_total - pagado);
    if (_falta < 0) _falta = 0.0;

    // Tope del cobro: si es una cuota específica, solo el saldo de esa cuota.
    // Si no, el total pendiente del conductor en esta cuota.
    double maximo = _falta;
    final tope = widget.montoMaximo;
    if (tope != null && tope > 0) {
      maximo = tope < maximo ? tope : maximo;
    } else if (widget.idCuotaEspecifica != null &&
        widget.montoInicial != null &&
        widget.montoInicial! > 0) {
      maximo = widget.montoInicial! < maximo ? widget.montoInicial! : maximo;
    }
    _maximo = maximo;

    double montoDefecto = _maximo;
    if (widget.montoInicial != null && widget.montoInicial! > 0) {
      montoDefecto = widget.montoInicial!;
    } else {
      final proxMonto = (widget.conductor['proximo_monto_pago'] as num?)
          ?.toDouble();
      if (proxMonto != null && proxMonto > 0 && proxMonto <= _maximo) {
        montoDefecto = proxMonto;
      }
    }
    if (montoDefecto > _maximo) montoDefecto = _maximo;

    _montoCtrl = TextEditingController(
      text: montoDefecto > 0
          ? (montoDefecto % 1 == 0
              ? montoDefecto.toInt().toString()
              : montoDefecto.toStringAsFixed(2))
          : '',
    );
  }

  @override
  void dispose() {
    _montoCtrl.dispose();
    super.dispose();
  }

  Future<void> _confirmarCobro() async {
    final monto = double.tryParse(_montoCtrl.text.trim()) ?? 0.0;
    if (monto < 1) {
      _mostrarSnack('El monto mínimo para cobrar es Bs. 1.');
      return;
    }
    if (monto > (_maximo + 0.01)) {
      _mostrarSnack(
        'El monto no puede superar ${formatearBs(_maximo)} para esta cuota.',
      );
      return;
    }

    setState(() => _procesando = true);

    try {
      final idUsuario = SesionService.instance.idUsuario ?? 'admin';
      final resCobro = await EconomiaRepo.instance.cobrarAConductor(
        idConductor: widget.conductor['id_conductor'].toString(),
        idTipoCuota: widget.idTipoCuota,
        montoACobrar: monto,
        metodo: _metodo,
        idUsuario: idUsuario,
        idCuotaEspecifica: widget.idCuotaEspecifica,
      );

      if (!mounted) return;
      // Pasamos también el desglose Efectivo + QR al modal de confirmación
      Navigator.pop(context, {
        'monto': monto,
        'metodo': _metodo,
        'desglose_efectivo': resCobro['desglose_efectivo'] ?? 0.0,
        'desglose_qr': resCobro['desglose_qr'] ?? 0.0,
        'saldo_restante': resCobro['saldo_restante'] ?? 0.0,
      });
    } catch (e) {
      if (mounted) {
        setState(() => _procesando = false);
        _mostrarSnack('Error al registrar cobro: $e');
      }
    }
  }

  void _validarMonto(String texto) {
    final limpio = texto.trim();
    final monto = double.tryParse(limpio);
    String? error;

    if (limpio.isNotEmpty) {
      if (monto == null) {
        error = 'Ingresa un monto válido.';
      } else if (monto < 1) {
        error = 'El monto mínimo es Bs. 1.';
      } else if (monto > (_maximo + 0.01)) {
        error =
            'El máximo para esta cuota es ${formatearBs(_maximo)}.';
      }
    }

    if (error != _errorMonto) {
      setState(() => _errorMonto = error);
    }
  }

  void _mostrarSnack(String mensaje) {
    AppSnackBar.error(context, mensaje);
  }

  @override
  Widget build(BuildContext context) {
    final nombre =
        widget.conductor['conductor_nombre']?.toString() ?? 'Conductor';
    final ci = widget.conductor['conductor_ci']?.toString() ?? 'S/CI';
    final foto = widget.conductor['conductor_foto']?.toString();
    final telefono = widget.conductor['conductor_telefono']?.toString();

    return PopScope(
      canPop: !_procesando,
      child: Dialog(
        backgroundColor: Colors.white,
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Padding(
            padding: const EdgeInsets.all(22),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Cabecera elegante
                  Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: const Color(0xFFD1FAE5),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: const Icon(
                          Icons.payments_rounded,
                          color: Color(0xFF059669),
                          size: 24,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Registrar Cobro',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 18,
                                color: Color(0xFF0F2B5B),
                                letterSpacing: -0.2,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              widget.cuotaNombre,
                              style: const TextStyle(
                                fontSize: 13,
                                color: Color(0xFF64748B),
                                fontWeight: FontWeight.w500,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Color(0xFF94A3B8),
                          size: 22,
                        ),
                        splashRadius: 20,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),

                  // Tarjeta del conductor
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
                    child: Row(
                      children: [
                        AvatarConductor(foto: foto, nombre: nombre, radio: 22),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                nombre,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                  color: Color(0xFF0F2B5B),
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'CI: $ci${telefono != null && telefono.isNotEmpty ? '  •  Cel: $telefono' : ''}',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: Color(0xFF64748B),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),

                  // Campo de monto
                  const Text(
                    'Monto a Cobrar (Bs.) *',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1E293B),
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: _montoCtrl,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: [
                      TextInputFormatter.withFunction((oldValue, newValue) {
                        if (newValue.text.isEmpty) return newValue;
                        final valido = RegExp(
                          r'^\d{0,9}([.]\d{0,2})?$',
                        ).hasMatch(newValue.text);
                        return valido ? newValue : oldValue;
                      }),
                    ],
                    onChanged: _validarMonto,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 17,
                      color: Color(0xFF0F2B5B),
                    ),
                    decoration: InputDecoration(
                      prefixIcon: const Padding(
                        padding: EdgeInsets.only(left: 14, right: 6),
                        child: Text(
                          'Bs.',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 16,
                            color: Color(0xFF059669),
                          ),
                        ),
                      ),
                      prefixIconConstraints: const BoxConstraints(
                        minWidth: 0,
                        minHeight: 0,
                      ),
                      filled: true,
                      fillColor: const Color(0xFFF8FAFC),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 14,
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: _errorMonto != null
                              ? const Color(0xFFDC2626)
                              : const Color(0xFFCBD5E1),
                          width: 1.2,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: _errorMonto != null
                              ? const Color(0xFFDC2626)
                              : const Color(0xFF00B074),
                          width: 2,
                        ),
                      ),
                    ),
                  ),
                  if (_errorMonto != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      _errorMonto!,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Color(0xFFDC2626),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),

                  // Selector moderno de Método de Pago
                  const Text(
                    'Método de Pago',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1E293B),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _buildMetodoOption(
                          id: 'efectivo',
                          label: 'Efectivo',
                          icono: Icons.payments_outlined,
                          colorActivo: const Color(0xFF00B074),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _buildMetodoOption(
                          id: 'qr',
                          label: 'Pago con QR',
                          icono: Icons.qr_code_2_rounded,
                          colorActivo: const Color(0xFF2563EB),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),

                  // Botones de acción alineados y modernos
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            side: const BorderSide(
                              color: Color(0xFFCBD5E1),
                              width: 1.2,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: _procesando
                              ? null
                              : () => Navigator.pop(context),
                          child: const Text(
                            'Cancelar',
                            style: TextStyle(
                              color: Color(0xFF475569),
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF00B074),
                            foregroundColor: Colors.white,
                            elevation: 0,
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed:
                              _procesando || _errorMonto != null || _maximo < 1
                              ? null
                              : _confirmarCobro,
                          child: _procesando
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    color: Colors.white,
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text(
                                  'Confirmar Cobro',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 14.5,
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
    );
  }

  Widget _buildMetodoOption({
    required String id,
    required String label,
    required IconData icono,
    required Color colorActivo,
  }) {
    final seleccionado = _metodo == id;
    return InkWell(
      onTap: () => setState(() => _metodo = id),
      borderRadius: BorderRadius.circular(14),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
        decoration: BoxDecoration(
          color: seleccionado
              ? colorActivo.withValues(alpha: 0.08)
              : const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: seleccionado ? colorActivo : const Color(0xFFE2E8F0),
            width: seleccionado ? 1.8 : 1.2,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icono,
              size: 20,
              color: seleccionado ? colorActivo : const Color(0xFF64748B),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: seleccionado ? FontWeight.bold : FontWeight.w500,
                  color: seleccionado ? colorActivo : const Color(0xFF475569),
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
