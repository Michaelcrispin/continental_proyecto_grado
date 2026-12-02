# 📈 Porcentaje de Cumplimiento por Objetivos — Proyecto de Grado

**Proyecto:** *Aplicación Móvil para el Control de Asistencia y el Cumplimiento de las Sanciones (Caso: Grupo Continental Trufi 101 – 127)*  
**Postulante:** Michael Crispin Mamani  
**Fecha de evaluación:** 2026-12-02

---

## 🏆 Resumen General de Avance

| Objetivo | Módulo / Alcance | Progreso | Porcentaje | Estado |
| :--- | :--- | :--- | :---: | :---: |
| **Objetivo Específico a)** | Registro centralizado de conductores | `██████████` | **100%** | ✅ Completo |
| **Objetivo Específico b)** | Registro de asistencia mediante GPS | `█████████░` | **95%** | ✅ Casi completo |
| **Objetivo Específico c)** | Control de vueltas de castigo con GPS | `█████████░` | **95%** | ✅ Casi completo |
| **Objetivo Específico d)** | Sanciones y generación de informes | `█████████░` | **90%** | 🟡 Falta 1 detalle |
| **Objetivo Específico e)** | Control económico (cuotas y Pasanaku) | `██████████` | **100%** | ✅ Completo |
| **🎯 OBJETIVO GENERAL** | **Sistema móvil integral (promedio global)** | `██████████` | **96%** | **🚀 Listo para pulido final** |

> **Cálculo del Objetivo General:**  
> `(100% + 95% + 95% + 90% + 100%) / 5 = 96%`

---

## 📋 Detalle por Cada Objetivo

### 1. Objetivo Específico a) — Registro centralizado de conductores — **100%**
> *"Desarrollar el registro centralizado de conductores, permitiendo almacenar sus datos en un solo lugar y evitando la duplicación de información al incorporar nuevos miembros al grupo."*

- **Ya hecho (100%):**
  - Base de datos centralizada (SQLite local + sincronización Supabase).
  - Formulario completo de conductor, vehículo y documentos (CI, licencia, RUAT, SOAT, foto de perfil).
  - Validación de CI único (evita duplicados) y alertas de documentos vencidos o por vencer.
  - Desactivación lógica ("Eliminar conductor") bloqueada si existen deudas/sanciones/Pasanakus pendientes; los inactivos aparecen en gris y fuera de la lista de activos.
- **Pendiente (0%):** Ninguno en la app.

---

### 2. Objetivo Específico b) — Registro de asistencia mediante GPS — **95%**
> *"Desarrollar el registro de asistencia mediante GPS, capturando la llegada de los conductores en los puntos de control de Cruce Villadela y Teleférico Amarillo, eliminando el uso de hojas de papel y la extracción manual de datos del equipo biométrico para su posterior envío a Excel y WhatsApp."*

- **Ya hecho (95%):**
  - Captura GPS con `geolocator`, filtro Kalman anti-saltos y geocerca Haversine con histéresis (3 lecturas consecutivas) en **Cruce Villadela (Parada A)** y **Teleférico Amarillo (Parada B)**.
  - Guardado inmediato sin internet en SQLite + sincronización automática con Supabase.
  - Pantalla de Control de Asistencias con contadores en tiempo real y consulta por fecha.
- **Pendiente (5%):**
  - Prueba final en campo con el APK compilado en celular físico Android (y alinear en el documento que los puntos son fijos con geocerca circular).

---

### 3. Objetivo Específico c) — Control de vueltas de castigo mediante GPS — **95%**
> *"Desarrollar el control de vueltas de castigo mediante GPS, registrando los recorridos completados por cada conductor sancionado entre ambos puntos de control, para facilitar la verificación de su cumplimiento."*

- **Ya hecho (95%):**
  - Detección automática del recorrido completo **A → B → A** (Villadela → Teleférico Amarillo → Villadela) con hora de salida, paso por B y llegada.
  - Validación del horario nocturno de castigo (`>= 21:00`).
  - Guardado del trazado GPS por vuelta y vista en mapa satelital para auditar vueltas cumplidas.
  - **Extra:** Monitoreo GPS en Vivo de toda la flota en línea con movimiento fluido en tiempo real.
- **Pendiente (5%):**
  - *(Opcional)* Mostrar badge de alerta de desvío (`> 20 m`) también en el mapa del supervisor (actualmente se detecta y muestra en la vista del conductor) + prueba final con APK.

---

### 4. Objetivo Específico d) — Sanciones y generación de informes — **90%**
> *"Controlar las sanciones y la generación de informes, permitiendo detectar tardanzas, registrar los castigos aplicados y generar reportes diarios para la directiva, reduciendo la elaboración manual y el envío de información por WhatsApp."*

- **Ya hecho (90%):**
  - Detección automática de tardanzas y creación automática de la sanción vinculada.
  - Conteo de vueltas cumplidas (`X/Y`), bloqueo de cierre con vueltas incompletas y cierre automático al completar.
  - Pantalla de Informes diarios consolidados y reporte rápido formateado para WhatsApp (atrasados + ausentes).
- **Pendiente (10%):**
  - Agregar **selector de fecha histórica** en `InformesScreen` para consultar informes diarios de días anteriores directamente desde esa pantalla (como indica HU07 / PA07).
  - Alinear el documento para que coincida con la regla actual (`08:00 AM` y `2 vueltas` desde `21:00`).

---

### 5. Objetivo Específico e) — Control económico — **100%**
> *"Desarrollar el control económico, permitiendo al secretario de Hacienda registrar y consultar de manera inmediata las cuotas de ayuda, el canastón de fin de año, las multas, las faltas a reuniones y el pasanaku, con el detalle de quién realizó cada pago, cuánto pagó y por qué."*

- **Ya hecho (100%):**
  - Módulo completo de **Apoyo Económico**, **Canastón**, **Multas**, **Faltas a Reuniones** (con control de asistencia a reuniones) y **Pasanaku** (con sorteo por ruleta/fichas/aleatorio/manual, acta y rondas).
  - Registro de cobros en **Efectivo** y **Pago con QR**, pagos parciales y recibos correlativos (`REC-YYYY-NNNNNN`).
  - **Dashboard de Cuotas** global (con filtro `Todo`, `Hoy`, `Mes`, `Año` y desglose Efectivo vs QR) y dashboard individual por cuota.
  - Generación de **PDFs limpios** (Recibo, Informe Económico General, Informe de Cuotas/Canastón) + **Informe Semanal WhatsApp**.
- **Pendiente (0%):** Ninguno en la app.

---

## 🎯 Resumen Final

- **Avance real del software respecto a los objetivos:** **96%**
- **Con solo agregar el selector de fecha en `InformesScreen` y generar el APK final, la app llega al 100% de los objetivos planteados.**
