import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_activity_recognition/flutter_activity_recognition.dart';

/// Estado físico de movimiento reportado por el sistema operativo:
/// - Android: Google Play Services Activity Recognition API
/// - iOS: Core Motion (`CMMotionActivityManager`)
enum EstadoActividad {
  desconocido,
  quieto,
  caminando,
  enVehiculo,
}

/// Servicio Singleton para detectar actividad física del teléfono (`STILL`, `WALKING`, `IN_VEHICLE`).
///
/// Permite:
/// - Congelar el punto azul cuando el celular está realmente quieto (`STILL`), evitando rebotes bajo techo.
/// - Liberar inmediatamente el seguimiento cuando el sensor físico detecta caminata o vehículo.
class ActividadMovimientoService {
  ActividadMovimientoService._internal();
  static final ActividadMovimientoService instance =
      ActividadMovimientoService._internal();

  final ValueNotifier<EstadoActividad> estadoNotifier =
      ValueNotifier<EstadoActividad>(EstadoActividad.desconocido);

  StreamSubscription<Activity>? _subActividad;
  ActivityConfidence _ultimaConfianza = ActivityConfidence.LOW;
  bool _iniciando = false;

  EstadoActividad get estadoActual => estadoNotifier.value;

  /// Verdadero cuando el sensor físico del teléfono confirma reposo (`STILL`) con confianza media o alta.
  bool get estaQuietoConfirmado =>
      estadoNotifier.value == EstadoActividad.quieto &&
      (_ultimaConfianza == ActivityConfidence.HIGH ||
          _ultimaConfianza == ActivityConfidence.MEDIUM);

  /// Verdadero cuando el sensor físico confirma desplazamiento (`WALKING`, `RUNNING`, `IN_VEHICLE`).
  bool get estaEnMovimientoConfirmado =>
      (estadoNotifier.value == EstadoActividad.caminando ||
          estadoNotifier.value == EstadoActividad.enVehiculo) &&
      (_ultimaConfianza == ActivityConfidence.HIGH ||
          _ultimaConfianza == ActivityConfidence.MEDIUM);

  /// Etiqueta corta para mostrar en la cabecera del mapa GPS.
  String get etiquetaAmigable {
    switch (estadoNotifier.value) {
      case EstadoActividad.quieto:
        return 'Quieto';
      case EstadoActividad.caminando:
        return 'Caminando';
      case EstadoActividad.enVehiculo:
        return 'En vehículo';
      case EstadoActividad.desconocido:
        return '';
    }
  }

  /// Inicia la escucha nativa de actividad física (solo en Android/iOS).
  /// Si el permiso es denegado o el dispositivo no tiene soporte, falla en silencio sin afectar el GPS.
  Future<void> iniciar() async {
    if (kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    if (_subActividad != null || _iniciando) return;

    _iniciando = true;
    try {
      final api = FlutterActivityRecognition.instance;
      var permiso = await api.checkPermission();
      if (permiso == ActivityPermission.DENIED) {
        permiso = await api.requestPermission();
      }
      if (permiso != ActivityPermission.GRANTED) {
        return;
      }

      _subActividad = api.activityStream.listen(
        (activity) {
          _ultimaConfianza = activity.confidence;
          final nuevo = _mapearTipo(activity.type);
          if (nuevo != EstadoActividad.desconocido ||
              estadoNotifier.value == EstadoActividad.desconocido) {
            estadoNotifier.value = nuevo;
          }
        },
        onError: (Object e) {
          debugPrint('ActividadMovimientoService error: $e');
        },
      );
    } catch (e) {
      debugPrint('ActividadMovimientoService no disponible: $e');
    } finally {
      _iniciando = false;
    }
  }

  /// Detiene la escucha del sensor de actividad.
  void detener() {
    _subActividad?.cancel();
    _subActividad = null;
    _ultimaConfianza = ActivityConfidence.LOW;
    estadoNotifier.value = EstadoActividad.desconocido;
  }

  EstadoActividad _mapearTipo(ActivityType type) {
    switch (type) {
      case ActivityType.STILL:
        return EstadoActividad.quieto;
      case ActivityType.WALKING:
      case ActivityType.RUNNING:
      case ActivityType.ON_BICYCLE:
        return EstadoActividad.caminando;
      case ActivityType.IN_VEHICLE:
        return EstadoActividad.enVehiculo;
      case ActivityType.UNKNOWN:
        return EstadoActividad.desconocido;
    }
  }
}
