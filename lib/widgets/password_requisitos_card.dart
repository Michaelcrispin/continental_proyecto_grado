import 'package:flutter/material.dart';

import '../core/validador_password.dart';

const _kVerdeOscuro = Color(0xFF02634C);
const _kMintBg = Color(0xFFE8F5EF);

/// Alerta compacta y limpia debajo del campo de contraseña.
/// Mientras escribes indica exactamente qué falta (o confirma en verde cuando es segura).
class PasswordRequisitosCard extends StatelessWidget {
  final TextEditingController controller;

  /// Mantenido por compatibilidad; la alerta solo se muestra cuando el usuario empieza a escribir.
  final bool soloMostrarSiTieneTexto;

  const PasswordRequisitosCard({
    super.key,
    required this.controller,
    this.soloMostrarSiTieneTexto = false,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (_, value, _) {
        final texto = value.text;
        if (texto.isEmpty) {
          return const SizedBox.shrink();
        }

        final eval = ValidadorPassword.evaluar(texto);

        return Container(
          margin: const EdgeInsets.only(top: 8),
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: eval.esSegura ? _kMintBg : const Color(0xFFFEF2F2),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: eval.esSegura
                  ? const Color(0xFFA8E6C8)
                  : const Color(0xFFFCA5A5),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                eval.esSegura
                    ? Icons.check_circle_rounded
                    : Icons.warning_amber_rounded,
                size: 17,
                color: eval.esSegura
                    ? _kVerdeOscuro
                    : const Color(0xFFDC2626),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  eval.esSegura
                      ? 'Contraseña segura.'
                      : eval.mensajeAlertaFaltantes,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: eval.esSegura
                        ? _kVerdeOscuro
                        : const Color(0xFFB91C1C),
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
