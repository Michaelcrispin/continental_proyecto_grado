import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/notificaciones_cuotas_service.dart';

/// Overlay global que muestra una notificación emergente superior estilo WhatsApp
/// en cualquier pantalla cuando llega un pago, nueva cuota, reunión o Pasanaku
/// (además de disparar la notificación nativa en la barra de Android).
class OverlayNotificacionWhatsapp extends StatefulWidget {
  final Widget child;
  const OverlayNotificacionWhatsapp({super.key, required this.child});

  @override
  State<OverlayNotificacionWhatsapp> createState() =>
      _OverlayNotificacionWhatsappState();
}

class _OverlayNotificacionWhatsappState
    extends State<OverlayNotificacionWhatsapp> {
  AvisoCuotaItem? _avisoActivo;

  @override
  void initState() {
    super.initState();
    NotificacionesCuotasService.instance.iniciar();
    NotificacionesCuotasService.instance.ultimoPopupNotifier.addListener(
      _onNuevoPopup,
    );
  }

  @override
  void dispose() {
    NotificacionesCuotasService.instance.ultimoPopupNotifier.removeListener(
      _onNuevoPopup,
    );
    super.dispose();
  }

  void _onNuevoPopup() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;
    final nuevo =
        NotificacionesCuotasService.instance.ultimoPopupNotifier.value;
    if (nuevo == null) return;
    try {
      HapticFeedback.heavyImpact();
      SystemSound.play(SystemSoundType.alert);
    } catch (_) {}
    setState(() => _avisoActivo = nuevo);
    Future.delayed(const Duration(seconds: 5), () {
      if (mounted && _avisoActivo?.id == nuevo.id) {
        setState(() => _avisoActivo = null);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.of(context).padding.top;
    return Stack(
      children: [
        widget.child,
        if (_avisoActivo != null)
          Positioned(
            top: topPad + 10,
            left: 14,
            right: 14,
            child: Material(
              color: Colors.transparent,
              child: Dismissible(
                key: ValueKey(_avisoActivo!.id),
                direction: DismissDirection.up,
                onDismissed: (_) => setState(() => _avisoActivo = null),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: const Color(0xFF10B981),
                      width: 1.4,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black38,
                        blurRadius: 16,
                        offset: Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: const Color(0xFF02634C),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.notifications_active_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    _avisoActivo!.titulo,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                ),
                                const Text(
                                  'ahora',
                                  style: TextStyle(
                                    color: Color(0xFF6EE7B7),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              _avisoActivo!.cuerpo,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Color(0xFFE2E8F0),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                height: 1.3,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        onTap: () => setState(() => _avisoActivo = null),
                        child: const Padding(
                          padding: EdgeInsets.all(4),
                          child: Icon(
                            Icons.close_rounded,
                            color: Color(0xFF94A3B8),
                            size: 18,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
