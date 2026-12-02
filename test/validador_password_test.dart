import 'package:continental/core/validador_password.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ValidadorPassword - Política de contraseña segura', () {
    test('Acepta contraseña que cumple los 5 requisitos sin espacios', () {
      final eval = ValidadorPassword.evaluar('Michael78*');
      expect(eval.esSegura, isTrue);
      expect(eval.cumplidos, 5);
      expect(eval.nivel, 'Segura');
      expect(eval.faltantes, isEmpty);
      expect(ValidadorPassword.validar('Michael78*'), isNull);
    });

    test('Detecta exactamente qué falta en ejemplo michael7878mz', () {
      final eval = ValidadorPassword.evaluar('michael7878mz');
      expect(eval.esSegura, isFalse);
      expect(eval.tieneLongitudMinima, isTrue);
      expect(eval.tieneMinuscula, isTrue);
      expect(eval.tieneNumero, isTrue);
      expect(eval.tieneMayuscula, isFalse);
      expect(eval.tieneSigno, isFalse);
      expect(
        eval.mensajeAlertaFaltantes,
        'Te falta: una letra mayúscula y un signo especial.',
      );
      expect(
        ValidadorPassword.validar('michael7878mz'),
        'Contraseña insegura. Te falta: una letra mayúscula y un signo especial.',
      );
    });

    test('Rechaza contraseñas cortas, sin número o con espacios', () {
      expect(ValidadorPassword.validar('Ab1*'), contains('mínimo 8 caracteres'));
      expect(ValidadorPassword.validar('Abcdefg*'), contains('un número'));
      expect(ValidadorPassword.validar('Abcdef 1*'), contains('quitar los espacios'));
    });

    test('Campo opcional vacío retorna null cuando obligatorio es false', () {
      expect(ValidadorPassword.validar('', obligatorio: false), isNull);
      expect(
        ValidadorPassword.validar('', obligatorio: true),
        'La contraseña es obligatoria.',
      );
    });
  });
}
