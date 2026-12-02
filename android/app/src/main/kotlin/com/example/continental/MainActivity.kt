package com.example.continental

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val CHANNEL_WHATSAPP = "continental/whatsapp"
    private val CHANNEL_NOTIF = "continental/notificaciones"
    private val CHANNEL_SEGUNDO_PLANO = "continental/segundo_plano"
    private val NOTIF_CHANNEL_ID = "continental_cuotas_alta"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        crearCanalNotificaciones()

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_WHATSAPP).setMethodCallHandler { call, result ->
            if (call.method == "enviarWhatsApp") {
                val texto = call.argument<String>("texto") ?: ""
                val telefono = call.argument<String>("telefono") ?: ""
                try {
                    val uri = if (telefono.isNotBlank()) {
                        val limpio = telefono.replace(Regex("[^0-9]"), "")
                        Uri.parse("whatsapp://send?phone=$limpio&text=${Uri.encode(texto)}")
                    } else {
                        Uri.parse("whatsapp://send?text=${Uri.encode(texto)}")
                    }
                    val intent = Intent(Intent.ACTION_VIEW, uri)
                    intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    startActivity(intent)
                    result.success(true)
                } catch (e: Exception) {
                    try {
                        val sendIntent = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, texto)
                            setPackage("com.whatsapp")
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(sendIntent)
                        result.success(true)
                    } catch (e2: Exception) {
                        result.error("WHATSAPP_ERROR", e2.message, null)
                    }
                }
            } else {
                result.notImplemented()
            }
        }

        // Canal nativo para mostrar notificaciones emergentes tipo WhatsApp en la barra superior de Android
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NOTIF).setMethodCallHandler { call, result ->
            when (call.method) {
                "mostrarNotificacion" -> {
                    val id = call.argument<Int>("id") ?: (System.currentTimeMillis() % 100000).toInt()
                    val titulo = call.argument<String>("titulo") ?: "Continental Trufi"
                    val cuerpo = call.argument<String>("cuerpo") ?: ""
                    mostrarNotificacionBarraAndroid(id, titulo, cuerpo)
                    result.success(true)
                }
                "solicitarPermiso" -> {
                    solicitarPermisoNotificacionesSiHaceFalta()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // Canal nativo para configurar permisos de 1 toque en segundo plano:
        // - Batería "Sin restricciones" (IGNORE_BATTERY_OPTIMIZATIONS)
        // - Ubicación "Todo el tiempo" (ACCESS_BACKGROUND_LOCATION)
        // - Notificaciones (POST_NOTIFICATIONS)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_SEGUNDO_PLANO).setMethodCallHandler { call, result ->
            when (call.method) {
                "configurarSegundoPlano" -> {
                    val solicitarBgLoc = call.argument<Boolean>("solicitarUbicacionFondo") ?: false
                    val pidioNotif = solicitarPermisoNotificacionesSiHaceFalta()
                    var bateriaOk = true
                    if (!pidioNotif) {
                        bateriaOk = solicitarIgnorarOptimizacionBateria()
                    }
                    // Evitar encimar dos diálogos nativos al mismo tiempo: si ya se aceptó batería, pedir ubicación en fondo
                    if (!pidioNotif && bateriaOk && solicitarBgLoc) {
                        solicitarUbicacionEnSegundoPlanoSiHaceFalta()
                    }
                    result.success(bateriaOk)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun solicitarIgnorarOptimizacionBateria(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        return try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            if (pm.isIgnoringBatteryOptimizations(packageName)) {
                true
            } else {
                val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                    data = Uri.parse("package:$packageName")
                }
                startActivity(intent)
                false
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun solicitarUbicacionEnSegundoPlanoSiHaceFalta() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return
        try {
            val tieneFine = ActivityCompat.checkSelfPermission(
                this,
                Manifest.permission.ACCESS_FINE_LOCATION
            ) == PackageManager.PERMISSION_GRANTED
            val tieneBg = ActivityCompat.checkSelfPermission(
                this,
                Manifest.permission.ACCESS_BACKGROUND_LOCATION
            ) == PackageManager.PERMISSION_GRANTED
            if (tieneFine && !tieneBg) {
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
                    10128
                )
            }
        } catch (_: Exception) {
        }
    }

    private fun crearCanalNotificaciones() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val sonido = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            val channel = NotificationChannel(
                NOTIF_CHANNEL_ID,
                "Avisos de Cuotas y Pasanaku",
                NotificationManager.IMPORTANCE_HIGH
            ).apply {
                description = "Notificaciones de nuevas cuotas, pagos, reuniones y Pasanaku"
                enableVibration(true)
                vibrationPattern = longArrayOf(0, 280, 120, 280)
                setSound(sonido, null)
            }
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.createNotificationChannel(channel)
        }
    }

    private fun solicitarPermisoNotificacionesSiHaceFalta(): Boolean {
        if (Build.VERSION.SDK_INT >= 33) {
            if (ActivityCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    10127
                )
                return true
            }
        }
        return false
    }

    private fun mostrarNotificacionBarraAndroid(id: Int, titulo: String, cuerpo: String) {
        crearCanalNotificaciones()
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pendingIntent = PendingIntent.getActivity(this, id, launchIntent, pendingFlags)
        val sonido = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)

        val builder = NotificationCompat.Builder(this, NOTIF_CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(titulo)
            .setContentText(cuerpo)
            .setStyle(NotificationCompat.BigTextStyle().bigText(cuerpo))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setDefaults(NotificationCompat.DEFAULT_ALL)
            .setSound(sonido)
            .setVibrate(longArrayOf(0, 280, 120, 280))
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .setColor(0xFF02634C.toInt())

        try {
            if (Build.VERSION.SDK_INT < 33 ||
                ActivityCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
            ) {
                NotificationManagerCompat.from(this).notify(id, builder.build())
            }
        } catch (_: Exception) {
        }
    }
}
