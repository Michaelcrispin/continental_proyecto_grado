import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Marcador de ubicación y navegación estilo Google Maps:
/// - Halo pulsante suave de dos ondas concéntricas.
/// - Cono luminoso direccional translúcido (`#4285F4`) que apunta hacia el rumbo real.
/// - Modo reposo/caminata: punto azul Google (`#1A73E8`) con borde blanco grueso, sombra
///   elevada y flecha de dirección (`Icons.navigation_rounded`) rotada con el rumbo.
/// - Modo vehículo (`enMovimiento = true`): disco blanco elevado estilo navegación Google Maps
///   con la flecha azul central rotando suavemente hacia la dirección de avance.
class UbicacionAzul extends StatefulWidget {
  const UbicacionAzul({
    super.key,
    this.rumboGrados = 0,
    this.rumboListenable,
    this.tamano = 120,
    this.tamanoPunto = 22,
    this.rumboValido = true,
    this.mostrarCono = true,
    this.conPulso = true,
    this.enMovimiento = false,
    this.color = const Color(0xFF1A73E8),
  });

  final double rumboGrados;

  /// Si se entrega, el widget escucha el rumbo sin reconstruir la pantalla completa.
  final ValueListenable<double>? rumboListenable;

  final double tamano;
  final double tamanoPunto;
  final bool rumboValido;
  final bool mostrarCono;
  final bool conPulso;

  /// Cuando es verdadero (vehículo circulando), usa el disco blanco con flecha azul
  /// estilo navegación activa de Google Maps.
  final bool enMovimiento;

  final Color color;

  @override
  State<UbicacionAzul> createState() => _UbicacionAzulState();
}

class _UbicacionAzulState extends State<UbicacionAzul>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulso;

  @override
  void initState() {
    super.initState();
    _pulso = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    );
    if (widget.conPulso) _pulso.repeat();
  }

  @override
  void didUpdateWidget(covariant UbicacionAzul oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.conPulso && !_pulso.isAnimating) {
      _pulso.repeat();
    } else if (!widget.conPulso && _pulso.isAnimating) {
      _pulso.stop();
    }
  }

  @override
  void dispose() {
    _pulso.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final listenable = widget.rumboListenable;
    if (listenable == null) return _construir(widget.rumboGrados);
    return ValueListenableBuilder<double>(
      valueListenable: listenable,
      builder: (context, rumbo, _) => _construir(rumbo),
    );
  }

  Widget _construir(double rumboGrados) {
    final rumbo = ((rumboGrados % 360) + 360) % 360;
    final radianes = rumbo * math.pi / 180;
    final tamano = widget.tamano;
    final diametro = widget.enMovimiento
        ? math.max(widget.tamanoPunto + 10.0, 36.0)
        : math.max(widget.tamanoPunto + 6.0, 28.0);

    return SizedBox(
      width: tamano,
      height: tamano,
      child: AnimatedBuilder(
        animation: _pulso,
        builder: (context, _) {
          final t = Curves.easeOut.transform(_pulso.value);
          final t2 = Curves.easeOut.transform((_pulso.value + 0.5) % 1.0);
          return Stack(
            alignment: Alignment.center,
            children: [
              // Doble halo pulsante suave estilo Google Maps
              if (widget.conPulso) ...[
                Container(
                  width: diametro + (tamano * 0.42) * t,
                  height: diametro + (tamano * 0.42) * t,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.color.withValues(alpha: 0.20 * (1 - t)),
                  ),
                ),
                Container(
                  width: diametro + (tamano * 0.42) * t2,
                  height: diametro + (tamano * 0.42) * t2,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.color.withValues(alpha: 0.14 * (1 - t2)),
                  ),
                ),
              ],

              // Cono de haz luminoso direccional
              if (widget.mostrarCono && widget.rumboValido)
                Transform.rotate(
                  angle: radianes,
                  child: CustomPaint(
                    size: Size.square(tamano),
                    painter: _ConoDireccionPainter(
                      color: const Color(0xFF4285F4),
                      radioInterior: diametro * 0.42,
                    ),
                  ),
                ),

              // Disco central estilo Google Maps (blanco en navegación / azul brillante en reposo)
              AnimatedContainer(
                duration: const Duration(milliseconds: 260),
                curve: Curves.easeOutCubic,
                width: diametro,
                height: diametro,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: widget.enMovimiento
                      ? const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Colors.white, Color(0xFFF1F5F9)],
                        )
                      : LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            const Color(0xFF4285F4),
                            widget.color,
                          ],
                        ),
                  border: Border.all(
                    color: widget.enMovimiento
                        ? const Color(0xFFDBEAFE)
                        : Colors.white,
                    width: widget.enMovimiento ? 2.4 : 3.2,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: widget.color.withValues(alpha: 0.36),
                      blurRadius: 10,
                      spreadRadius: 1,
                      offset: const Offset(0, 3),
                    ),
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.22),
                      blurRadius: 5,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Center(
                  child: Transform.rotate(
                    angle: widget.rumboValido ? radianes : 0.0,
                    child: Icon(
                      Icons.navigation_rounded,
                      color: widget.enMovimiento ? widget.color : Colors.white,
                      size: widget.enMovimiento
                          ? diametro * 0.62
                          : diametro * 0.56,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Cono luminoso translúcido que sale desde el punto azul hacia el rumbo actual.
class _ConoDireccionPainter extends CustomPainter {
  const _ConoDireccionPainter({
    required this.color,
    required this.radioInterior,
  });

  final Color color;
  final double radioInterior;

  @override
  void paint(Canvas canvas, Size size) {
    final centro = Offset(size.width / 2, size.height / 2);
    final radioExterior = math.min(size.width, size.height) / 2 - 2;
    const apertura = 30 * math.pi / 180;

    final inicioArco = -math.pi / 2 - apertura;
    final finArco = -math.pi / 2 + apertura;

    final p1 =
        centro +
        Offset(math.cos(inicioArco), math.sin(inicioArco)) * radioExterior;
    final pi1 =
        centro +
        Offset(math.cos(inicioArco), math.sin(inicioArco)) * radioInterior;
    final pi2 =
        centro + Offset(math.cos(finArco), math.sin(finArco)) * radioInterior;

    final path = Path()
      ..moveTo(pi1.dx, pi1.dy)
      ..lineTo(p1.dx, p1.dy)
      ..arcTo(
        Rect.fromCircle(center: centro, radius: radioExterior),
        inicioArco,
        apertura * 2,
        false,
      )
      ..lineTo(pi2.dx, pi2.dy)
      ..arcTo(
        Rect.fromCircle(center: centro, radius: radioInterior),
        finArco,
        -apertura * 2,
        false,
      )
      ..close();

    final paint = Paint()
      ..shader = ui.Gradient.radial(
        centro,
        radioExterior,
        [
          color.withValues(alpha: 0.50),
          color.withValues(alpha: 0.22),
          color.withValues(alpha: 0.0),
        ],
        const [0.28, 0.68, 1.0],
      );

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _ConoDireccionPainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.radioInterior != radioInterior;
  }
}
