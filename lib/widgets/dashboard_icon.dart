import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Ícono vectorial estilo monitor con gráfico de torta, barras y línea de tendencia
/// para identificar visualmente todos los accesos a secciones de Dashboard / Estadísticas.
class DashboardIcon extends StatelessWidget {
  final double size;

  const DashboardIcon({super.key, this.size = 26});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _DashboardIconPainter()),
    );
  }
}

/// Botón destacado en recuadro blanco con sombra para encabezados verdes oscuros,
/// haciendo evidente que al tocarlo se abre la sección de Dashboard.
class DashboardHeaderButton extends StatelessWidget {
  final VoidCallback onTap;
  final String tooltip;
  final double boxSize;

  const DashboardHeaderButton({
    super.key,
    required this.onTap,
    this.tooltip = 'Abrir Dashboard',
    this.boxSize = 40,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(13),
        elevation: 2,
        shadowColor: Colors.black.withValues(alpha: 0.18),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(13),
          child: SizedBox(
            width: boxSize,
            height: boxSize,
            child: Center(
              child: DashboardIcon(size: boxSize * 0.68),
            ),
          ),
        ),
      ),
    );
  }
}

class _DashboardIconPainter extends CustomPainter {
  // Paleta monocromática en verdes corporativos de Sindicato Continental
  static const _verdeOscuro = Color(0xFF02634C);
  static const _verdeMedio = Color(0xFF059669);
  static const _verdeClaro = Color(0xFF10B981);
  static const _verdeMenta = Color(0xFF6EE7B7);
  static const _pantallaMenta = Color(0xFFF0FDF4);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    // 1. Base / soporte inferior del monitor en verde medio
    final standPath = Path()
      ..moveTo(w * 0.37, h * 0.77)
      ..lineTo(w * 0.63, h * 0.77)
      ..lineTo(w * 0.68, h * 0.91)
      ..lineTo(w * 0.32, h * 0.91)
      ..close();
    canvas.drawPath(
      standPath,
      Paint()..color = _verdeMedio,
    );
    // Pie horizontal del soporte
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.25, h * 0.90, w * 0.50, h * 0.065),
        Radius.circular(w * 0.04),
      ),
      Paint()..color = _verdeOscuro,
    );

    // 2. Marco exterior del monitor en verde oscuro corporativo
    final outerRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.04, h * 0.07, w * 0.92, h * 0.71),
      Radius.circular(w * 0.11),
    );
    canvas.drawRRect(
      outerRect,
      Paint()..color = _verdeOscuro,
    );

    // 3. Pantalla interior verde menta muy clara para máximo contraste
    final screenRect = RRect.fromRectAndRadius(
      Rect.fromLTWH(w * 0.11, h * 0.14, w * 0.78, h * 0.57),
      Radius.circular(w * 0.05),
    );
    canvas.drawRRect(
      screenRect,
      Paint()..color = _pantallaMenta,
    );

    // 4. Gráfico circular (torta) en 3 tonos de verde arriba a la izquierda
    final pieCenter = Offset(w * 0.28, h * 0.31);
    final pieRadius = w * 0.11;
    final pieRect = Rect.fromCircle(center: pieCenter, radius: pieRadius);
    // Segmento verde oscuro
    canvas.drawArc(
      pieRect,
      -math.pi / 2,
      math.pi * 0.75,
      true,
      Paint()..color = _verdeOscuro,
    );
    // Segmento verde claro
    canvas.drawArc(
      pieRect,
      math.pi * 0.25,
      math.pi * 0.65,
      true,
      Paint()..color = _verdeClaro,
    );
    // Segmento verde menta
    canvas.drawArc(
      pieRect,
      math.pi * 0.90,
      math.pi * 0.60,
      true,
      Paint()..color = _verdeMenta,
    );

    // 5. Líneas de KPI debajo del gráfico circular
    final linePaint = Paint()
      ..color = _verdeMedio
      ..strokeWidth = math.max(1.2, h * 0.042)
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(w * 0.18, h * 0.50),
      Offset(w * 0.34, h * 0.50),
      linePaint,
    );
    canvas.drawLine(
      Offset(w * 0.18, h * 0.58),
      Offset(w * 0.39, h * 0.58),
      linePaint,
    );
    canvas.drawLine(
      Offset(w * 0.18, h * 0.65),
      Offset(w * 0.31, h * 0.65),
      linePaint,
    );

    // 6. Tres barras verticales ascendentes en gama de verdes a la derecha
    final barW = w * 0.085;
    final barBaseY = h * 0.66;
    // Barra 1 (verde menta)
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        Rect.fromLTRB(w * 0.50, h * 0.49, w * 0.50 + barW, barBaseY),
        topLeft: Radius.circular(w * 0.025),
        topRight: Radius.circular(w * 0.025),
      ),
      Paint()..color = _verdeMenta,
    );
    // Barra 2 (verde claro)
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        Rect.fromLTRB(w * 0.625, h * 0.54, w * 0.625 + barW, barBaseY),
        topLeft: Radius.circular(w * 0.025),
        topRight: Radius.circular(w * 0.025),
      ),
      Paint()..color = _verdeClaro,
    );
    // Barra 3 (verde oscuro corporativo)
    canvas.drawRRect(
      RRect.fromRectAndCorners(
        Rect.fromLTRB(w * 0.75, h * 0.43, w * 0.75 + barW, barBaseY),
        topLeft: Radius.circular(w * 0.025),
        topRight: Radius.circular(w * 0.025),
      ),
      Paint()..color = _verdeOscuro,
    );

    // 7. Línea de tendencia con nodos verdes encima de las barras
    final p1 = Offset(w * 0.542, h * 0.34);
    final p2 = Offset(w * 0.667, h * 0.42);
    final p3 = Offset(w * 0.792, h * 0.26);

    final trendPaint = Paint()
      ..color = _verdeOscuro
      ..strokeWidth = math.max(1.3, h * 0.045)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    final trendPath = Path()
      ..moveTo(p1.dx, p1.dy)
      ..lineTo(p2.dx, p2.dy)
      ..lineTo(p3.dx, p3.dy);
    canvas.drawPath(trendPath, trendPaint);

    final dotR = math.max(1.5, w * 0.048);
    canvas.drawCircle(p1, dotR, Paint()..color = _verdeClaro);
    canvas.drawCircle(p2, dotR, Paint()..color = _verdeMedio);
    canvas.drawCircle(p3, dotR, Paint()..color = _verdeOscuro);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
