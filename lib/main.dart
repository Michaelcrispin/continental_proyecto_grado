import 'package:flutter/material.dart';
import 'core/app_theme.dart';
import 'screens/splash_screen.dart';
import 'services/supabase_sync_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Inicia la sincronización automática y en tiempo real con Supabase (multi-dispositivo)
  SupabaseSyncService.instance.inicializar();
  runApp(const MyApp());
}

/// Comportamiento global de scroll para toda la aplicación:
/// - Evita el rebote elástico que despegaba la cabecera verde y dejaba ver un espacio blanco arriba.
/// - Elimina el efecto de estiramiento/brillo de Android 12+ al llegar al tope superior o inferior.
class _ContinentalScrollBehavior extends MaterialScrollBehavior {
  const _ContinentalScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) =>
      const ClampingScrollPhysics(); // Mantiene la cabecera fija sin rebote superior

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child; // Quita el estiramiento/sombra visual del overscroll en Android
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Continental Trufi',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme, // Aplicando nuestro tema global
      scrollBehavior: const _ContinentalScrollBehavior(), // Aplica el scroll sin espacio blanco en toda la app
      home: const SplashScreen(),
    );
  }
}
