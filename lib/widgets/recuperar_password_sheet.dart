import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/validador_password.dart';
import '../services/recuperacion_password_service.dart';
import '../services/supabase_sync_service.dart';
import 'app_snackbar.dart';
import 'password_requisitos_card.dart';

const _kVerdeOscuro = Color(0xFF02634C);
const _kMentaInput = Color(0xFFE8F5EF);

/// Modal 100% interno (sin WhatsApp ni correo externo) para solicitar
/// aprobación a Administración y crear una nueva contraseña en tiempo real.
class RecuperarPasswordSheet extends StatefulWidget {
  final String identificadorInicial;
  const RecuperarPasswordSheet({
    super.key,
    this.identificadorInicial = '',
  });

  @override
  State<RecuperarPasswordSheet> createState() => _RecuperarPasswordSheetState();
}

class _RecuperarPasswordSheetState extends State<RecuperarPasswordSheet> {
  late final TextEditingController _idCtrl;
  final TextEditingController _pass1Ctrl = TextEditingController();
  final TextEditingController _pass2Ctrl = TextEditingController();

  SolicitudPasswordItem? _solicitud;
  bool _cargandoInicial = true;
  bool _cargando = false;
  bool _verificandoEstado = false;
  bool _obscure1 = true;
  bool _obscure2 = true;
  String? _error;
  Timer? _timerPoll;

  @override
  void initState() {
    super.initState();
    _idCtrl = TextEditingController(text: widget.identificadorInicial);
    SupabaseSyncService.instance.cambiosRemotosNotifier.addListener(
      _onCambiosRemotos,
    );
    unawaited(_restaurarSolicitudActiva());
  }

  Future<void> _restaurarSolicitudActiva() async {
    try {
      // Primero leemos rápido de SQLite local para mostrar de inmediato la solicitud ya enviada
      final local = await RecuperacionPasswordService.instance
          .obtenerSolicitudActivaGuardada(sincronizar: false);
      if (mounted && local != null) {
        _aplicarSolicitudRestaurada(local);
      }

      // Luego sincronizamos con Supabase para detectar si ya fue aprobada o rechazada mientras estaba cerrada
      final remota = await RecuperacionPasswordService.instance
          .obtenerSolicitudActivaGuardada(sincronizar: true);
      if (!mounted) return;
      if (remota != null) {
        _aplicarSolicitudRestaurada(remota);
      } else {
        setState(() {
          _solicitud = null;
          _cargandoInicial = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _cargandoInicial = false);
    }
  }

  void _aplicarSolicitudRestaurada(SolicitudPasswordItem sol) {
    final idGuardado = sol.ci.isNotEmpty
        ? sol.ci
        : (sol.gmail.isNotEmpty ? sol.gmail : sol.identificadorUsado);
    if (idGuardado.isNotEmpty) {
      _idCtrl.text = idGuardado;
    }
    setState(() {
      _solicitud = sol;
      _cargandoInicial = false;
    });
    if (sol.estado == 'pendiente') {
      _iniciarAutoVerificacion();
    } else {
      _timerPoll?.cancel();
    }
  }

  Future<void> _cambiarDeCuenta() async {
    _timerPoll?.cancel();
    await RecuperacionPasswordService.instance.limpiarSolicitudActivaGuardada();
    if (!mounted) return;
    setState(() {
      _solicitud = null;
      _error = null;
      _idCtrl.clear();
      _pass1Ctrl.clear();
      _pass2Ctrl.clear();
    });
  }

  @override
  void dispose() {
    _timerPoll?.cancel();
    SupabaseSyncService.instance.cambiosRemotosNotifier.removeListener(
      _onCambiosRemotos,
    );
    _idCtrl.dispose();
    _pass1Ctrl.dispose();
    _pass2Ctrl.dispose();
    super.dispose();
  }

  void _onCambiosRemotos() {
    if (_solicitud != null && _solicitud!.estado == 'pendiente') {
      unawaited(_refrescarEstado(silencioso: true));
    }
  }

  void _iniciarAutoVerificacion() {
    _timerPoll?.cancel();
    _timerPoll = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!mounted) return;
      if (_solicitud != null && _solicitud!.estado == 'pendiente') {
        unawaited(_refrescarEstado(silencioso: true));
      } else {
        _timerPoll?.cancel();
      }
    });
  }

  Future<void> _enviarSolicitud() async {
    final id = _idCtrl.text.trim();
    if (id.isEmpty) {
      setState(() => _error = 'Ingresa tu CI o correo electrónico.');
      return;
    }

    setState(() {
      _cargando = true;
      _error = null;
    });

    try {
      final sol = await RecuperacionPasswordService.instance.crearSolicitud(id);
      if (!mounted) return;
      setState(() {
        _solicitud = sol;
        _cargando = false;
      });
      if (sol.estado == 'pendiente') {
        _iniciarAutoVerificacion();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cargando = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _refrescarEstado({bool silencioso = false}) async {
    final solActual = _solicitud;
    if (solActual == null || _verificandoEstado) return;
    _verificandoEstado = true;
    if (!silencioso && mounted) {
      setState(() => _error = null);
    }

    try {
      final actualizada = await RecuperacionPasswordService.instance
          .obtenerUltimaSolicitudDeUsuario(
        solActual.idUsuario,
        sincronizar: true,
      );
      if (!mounted) return;
      if (actualizada != null) {
        setState(() => _solicitud = actualizada);
        if (actualizada.estado != 'pendiente') {
          _timerPoll?.cancel();
        }
      }
    } catch (_) {
    } finally {
      _verificandoEstado = false;
    }
  }

  Future<void> _guardarNuevaPassword() async {
    final sol = _solicitud;
    if (sol == null) return;

    final p1 = _pass1Ctrl.text;
    final p2 = _pass2Ctrl.text;

    final errorSeguridad = ValidadorPassword.validar(p1, obligatorio: true);
    if (errorSeguridad != null) {
      setState(() => _error = errorSeguridad);
      return;
    }
    if (p1 != p2) {
      setState(() => _error = 'Las contraseñas no coinciden.');
      return;
    }

    setState(() {
      _cargando = true;
      _error = null;
    });

    try {
      await RecuperacionPasswordService.instance.completarCambioPassword(
        idBitacora: sol.idBitacora,
        idUsuario: sol.idUsuario,
        nuevaPassword: p1,
      );
      if (!mounted) return;
      final identificadorFinal = sol.ci.isNotEmpty
          ? sol.ci
          : (sol.gmail.isNotEmpty ? sol.gmail : _idCtrl.text.trim());
      Navigator.pop(context, identificadorFinal);
      AppSnackBar.exito(
        context,
        'Contraseña actualizada con éxito. Ya puedes iniciar sesión.',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _cargando = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final sol = _solicitud;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 12, 22, 26),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Píldora superior
              Center(
                child: Container(
                  width: 44,
                  height: 4.5,
                  decoration: BoxDecoration(
                    color: const Color(0xFFCBD5E1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Encabezado
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: _kMentaInput,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Icon(
                      Icons.lock_reset_rounded,
                      color: _kVerdeOscuro,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Recuperar contraseña',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                            color: Color(0xFF0F172A),
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Con autorización directa de Administración',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Color(0xFF64748B),
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.close_rounded,
                      color: Color(0xFF64748B),
                    ),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 18),

              // Error banner
              if (_error != null)
                Container(
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEE2E2),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFFCA5A5)),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        color: Color(0xFFDC2626),
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _error!,
                          style: const TextStyle(
                            color: Color(0xFFDC2626),
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

              // Contenido según estado de la solicitud
              if (_cargandoInicial)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Column(
                    children: [
                      _AnimacionTresPuntos(color: _kVerdeOscuro),
                      SizedBox(height: 10),
                      Text(
                        'Verificando solicitud...',
                        style: TextStyle(
                          fontSize: 13,
                          color: Color(0xFF64748B),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                )
              else if (sol == null)
                _buildPasoIdentificacion()
              else if (sol.estado == 'pendiente')
                _buildPasoEsperando(sol)
              else if (sol.estaAprobadaVigente())
                _buildPasoNuevaPassword(sol)
              else
                _buildPasoRechazadaOExpirada(sol),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPasoIdentificacion() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'Ingresa tu CI o correo electrónico. Se enviará una solicitud a la Administración para autorizar el cambio de tu contraseña.',
          style: TextStyle(
            fontSize: 13.5,
            color: Color(0xFF475569),
            height: 1.4,
          ),
        ),
        const SizedBox(height: 16),
        Container(
          decoration: BoxDecoration(
            color: _kMentaInput,
            borderRadius: BorderRadius.circular(16),
          ),
          child: TextField(
            controller: _idCtrl,
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _enviarSolicitud(),
            style: const TextStyle(
              color: Color(0xFF0F172A),
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
            decoration: const InputDecoration(
              prefixIcon: Icon(
                Icons.badge_outlined,
                color: _kVerdeOscuro,
              ),
              hintText: 'CI o Correo electrónico',
              hintStyle: TextStyle(color: Color(0xFF6B7280), fontSize: 14),
              border: InputBorder.none,
              contentPadding: EdgeInsets.symmetric(vertical: 16),
            ),
          ),
        ),
        const SizedBox(height: 18),
        SizedBox(
          height: 52,
          child: ElevatedButton.icon(
            onPressed: _cargando ? null : _enviarSolicitud,
            style: ElevatedButton.styleFrom(
              backgroundColor: _kVerdeOscuro,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(26),
              ),
            ),
            icon: _cargando
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2.3,
                    ),
                  )
                : const Icon(Icons.send_rounded, size: 20),
            label: Text(
              _cargando ? 'Enviando solicitud...' : 'Solicitar restablecimiento',
              style: const TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPasoEsperando(SolicitudPasswordItem sol) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: _kMentaInput,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0xFFA8E6C8), width: 1.4),
          ),
          child: Column(
            children: [
              const _AnimacionTresPuntos(color: _kVerdeOscuro),
              const SizedBox(height: 12),
              const Text(
                'Esperando aprobación de Administración',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: _kVerdeOscuro,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Cuenta: ${sol.nombre} · ${sol.etiquetaIdentificador}',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF0F172A),
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'Tu solicitud ya llegó a los administradores. En cuanto la aprueben, aquí mismo se habilitará el formulario para crear tu nueva contraseña.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12.5,
                  color: Color(0xFF065F46),
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 48,
          child: OutlinedButton.icon(
            onPressed: () => _refrescarEstado(silencioso: false),
            style: OutlinedButton.styleFrom(
              side: const BorderSide(color: _kVerdeOscuro, width: 1.4),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(24),
              ),
            ),
            icon: const Icon(Icons.refresh_rounded, color: _kVerdeOscuro),
            label: const Text(
              'Verificar estado ahora',
              style: TextStyle(
                color: _kVerdeOscuro,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        TextButton(
          onPressed: _cambiarDeCuenta,
          child: const Text(
            'Cambiar de cuenta',
            style: TextStyle(
              color: Color(0xFF64748B),
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPasoNuevaPassword(SolicitudPasswordItem sol) {
    final mins = sol.minutosRestantes();
    final autorizo = sol.aprobadoPor ?? 'Administración';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0xFFECFDF5),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFF6EE7B7), width: 1.3),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.verified_rounded,
                color: Color(0xFF059669),
                size: 26,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Solicitud aprobada',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w900,
                        color: Color(0xFF065F46),
                      ),
                    ),
                    Text(
                      'Autorizado por $autorizo · Válido por $mins min',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF047857),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Text(
          'Crea una nueva contraseña para ${sol.nombre}:',
          style: const TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: Color(0xFF334155),
          ),
        ),
        const SizedBox(height: 12),
        Container(
          decoration: BoxDecoration(
            color: _kMentaInput,
            borderRadius: BorderRadius.circular(16),
          ),
          child: TextField(
            controller: _pass1Ctrl,
            obscureText: _obscure1,
            style: const TextStyle(
              color: Color(0xFF0F172A),
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
            decoration: InputDecoration(
              prefixIcon: const Icon(
                Icons.lock_outline_rounded,
                color: _kVerdeOscuro,
              ),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscure1
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  color: const Color(0xFF6B7280),
                ),
                onPressed: () => setState(() => _obscure1 = !_obscure1),
              ),
              hintText: 'Nueva contraseña',
              hintStyle: const TextStyle(color: Color(0xFF6B7280), fontSize: 14),
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: 16),
            ),
          ),
        ),
        PasswordRequisitosCard(controller: _pass1Ctrl),
        const SizedBox(height: 12),
        Container(
          decoration: BoxDecoration(
            color: _kMentaInput,
            borderRadius: BorderRadius.circular(16),
          ),
          child: TextField(
            controller: _pass2Ctrl,
            obscureText: _obscure2,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _guardarNuevaPassword(),
            style: const TextStyle(
              color: Color(0xFF0F172A),
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
            decoration: InputDecoration(
              prefixIcon: const Icon(
                Icons.lock_person_outlined,
                color: _kVerdeOscuro,
              ),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscure2
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  color: const Color(0xFF6B7280),
                ),
                onPressed: () => setState(() => _obscure2 = !_obscure2),
              ),
              hintText: 'Confirmar nueva contraseña',
              hintStyle: const TextStyle(color: Color(0xFF6B7280), fontSize: 14),
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: 16),
            ),
          ),
        ),
        const SizedBox(height: 18),
        SizedBox(
          height: 52,
          child: ElevatedButton.icon(
            onPressed: _cargando ? null : _guardarNuevaPassword,
            style: ElevatedButton.styleFrom(
              backgroundColor: _kVerdeOscuro,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(26),
              ),
            ),
            icon: _cargando
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      color: Colors.white,
                      strokeWidth: 2.3,
                    ),
                  )
                : const Icon(Icons.check_circle_rounded, size: 20),
            label: Text(
              _cargando ? 'Guardando...' : 'Guardar nueva contraseña',
              style: const TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPasoRechazadaOExpirada(SolicitudPasswordItem sol) {
    final esRechazada = sol.estado == 'rechazada';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: const Color(0xFFFEF2F2),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0xFFFCA5A5), width: 1.2),
          ),
          child: Column(
            children: [
              Icon(
                esRechazada ? Icons.cancel_rounded : Icons.timer_off_rounded,
                color: const Color(0xFFDC2626),
                size: 34,
              ),
              const SizedBox(height: 8),
              Text(
                esRechazada
                    ? 'Solicitud rechazada'
                    : 'Autorización vencida',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF991B1B),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                esRechazada
                    ? 'La Administración rechazó la solicitud anterior. Puedes enviar una nueva si necesitas ayuda.'
                    : 'El tiempo de 30 minutos para cambiar tu contraseña venció. Puedes enviar una nueva solicitud.',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: Color(0xFF7F1D1D),
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 50,
          child: ElevatedButton.icon(
            onPressed: _cargando
                ? null
                : () {
                    setState(() {
                      _solicitud = null;
                      _error = null;
                    });
                    _enviarSolicitud();
                  },
            style: ElevatedButton.styleFrom(
              backgroundColor: _kVerdeOscuro,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(25),
              ),
            ),
            icon: const Icon(Icons.send_rounded, size: 19),
            label: const Text(
              'Enviar nueva solicitud',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ),
        ),
        const SizedBox(height: 6),
        TextButton(
          onPressed: _cambiarDeCuenta,
          child: const Text(
            'Usar otra cuenta',
            style: TextStyle(
              color: Color(0xFF64748B),
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

/// Animación suave de 3 puntos (estilo escribiendo/esperando) en lugar de un spinner circular.
class _AnimacionTresPuntos extends StatefulWidget {
  final Color color;
  const _AnimacionTresPuntos({required this.color});

  @override
  State<_AnimacionTresPuntos> createState() => _AnimacionTresPuntosState();
}

class _AnimacionTresPuntosState extends State<_AnimacionTresPuntos>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 28,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (_, _) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(3, (index) {
              final fase = (_controller.value * 2 * math.pi) - (index * 0.9);
              final onda = (math.sin(fase) + 1) / 2; // 0.0 .. 1.0
              final offsetY = -6.0 * onda;
              final escala = 0.78 + (0.34 * onda);
              final opacidad = 0.42 + (0.58 * onda);

              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5),
                child: Transform.translate(
                  offset: Offset(0, offsetY),
                  child: Transform.scale(
                    scale: escala,
                    child: Container(
                      width: 11,
                      height: 11,
                      decoration: BoxDecoration(
                        color: widget.color.withValues(alpha: opacidad),
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
              );
            }),
          );
        },
      ),
    );
  }
}
