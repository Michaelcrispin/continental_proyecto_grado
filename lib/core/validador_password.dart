/// Evaluación detallada de una contraseña contra la política de seguridad
/// del Sindicato Continental Trufi (estándar OWASP).
class EvaluacionPassword {
  final bool tieneLongitudMinima;
  final bool sinEspacios;
  final bool tieneMayuscula;
  final bool tieneMinuscula;
  final bool tieneNumero;
  final bool tieneSigno;

  const EvaluacionPassword({
    required this.tieneLongitudMinima,
    required this.sinEspacios,
    required this.tieneMayuscula,
    required this.tieneMinuscula,
    required this.tieneNumero,
    required this.tieneSigno,
  });

  /// Verdadero solo cuando cumple los 5 requisitos y no contiene espacios.
  bool get esSegura =>
      tieneLongitudMinima &&
      sinEspacios &&
      tieneMayuscula &&
      tieneMinuscula &&
      tieneNumero &&
      tieneSigno;

  /// Cantidad de requisitos principales cumplidos (0 a 5).
  int get cumplidos {
    int n = 0;
    if (tieneLongitudMinima) n++;
    if (tieneMayuscula) n++;
    if (tieneMinuscula) n++;
    if (tieneNumero) n++;
    if (tieneSigno) n++;
    return n;
  }

  /// Progreso normalizado (0.0 a 1.0) para la barra de fortaleza.
  double get progreso => cumplidos / 5.0;

  /// Etiqueta de fortaleza: 'Débil', 'Media' o 'Segura'.
  String get nivel {
    if (esSegura) return 'Segura';
    if (cumplidos >= 3 && sinEspacios) return 'Media';
    return 'Débil';
  }

  /// Lista legible de requisitos que aún faltan por cumplir.
  List<String> get faltantes {
    final lista = <String>[];
    if (!tieneLongitudMinima) lista.add('mínimo 8 caracteres');
    if (!tieneMayuscula) lista.add('una letra mayúscula');
    if (!tieneMinuscula) lista.add('una letra minúscula');
    if (!tieneNumero) lista.add('un número');
    if (!tieneSigno) lista.add('un signo especial');
    if (!sinEspacios) lista.add('quitar los espacios');
    return lista;
  }

  /// Alerta redactada en español indicando exactamente qué falta en la contraseña.
  String get mensajeAlertaFaltantes {
    final f = faltantes;
    if (f.isEmpty) return '';
    if (f.length == 1) return 'Te falta: ${f.first}.';
    final inicio = f.sublist(0, f.length - 1).join(', ');
    return 'Te falta: $inicio y ${f.last}.';
  }
}

/// Validador centralizado de contraseñas seguras (para creación y restablecimiento).
class ValidadorPassword {
  ValidadorPassword._();

  static const int longitudMinima = 8;

  static final RegExp _reMayuscula = RegExp(r'[A-ZÁÉÍÓÚÑ]');
  static final RegExp _reMinuscula = RegExp(r'[a-záéíóúñ]');
  static final RegExp _reNumero = RegExp(r'[0-9]');
  static final RegExp _reSigno = RegExp(r'[^a-zA-Z0-9áéíóúÁÉÍÓÚñÑ\s]');
  static final RegExp _reEspacio = RegExp(r'\s');

  static EvaluacionPassword evaluar(String password) {
    return EvaluacionPassword(
      tieneLongitudMinima: password.length >= longitudMinima,
      sinEspacios: !_reEspacio.hasMatch(password),
      tieneMayuscula: _reMayuscula.hasMatch(password),
      tieneMinuscula: _reMinuscula.hasMatch(password),
      tieneNumero: _reNumero.hasMatch(password),
      tieneSigno: _reSigno.hasMatch(password),
    );
  }

  /// Valida una contraseña para formularios (`TextFormField.validator`) y servicios.
  /// Devuelve `null` si es válida, o el mensaje exacto con lo que falta si no lo es.
  static String? validar(String? valor, {bool obligatorio = true}) {
    final raw = valor ?? '';
    if (raw.isEmpty) {
      return obligatorio ? 'La contraseña es obligatoria.' : null;
    }
    final eval = evaluar(raw);
    if (!eval.esSegura) {
      return 'Contraseña insegura. ${eval.mensajeAlertaFaltantes}';
    }
    return null;
  }
}
