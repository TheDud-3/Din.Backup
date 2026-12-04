# DinTech Backup

**Estado: Beta en desarrollo.** El flujo y el manifiesto de aplicaciones siguen evolucionando; revisa la simulación y conserva una copia adicional antes de usarlo con datos importantes.

Herramienta de PowerShell para preparar un respaldo de migración de Windows en un disco extraíble. Está pensada para guardar los datos del usuario y las preferencias de programas que se usan con frecuencia, y para ayudar a reinstalarlos después de una instalación limpia.

## Qué guarda

- Inventario de programas de Windows, Microsoft Store, `winget` y aplicaciones portables configuradas.
- Selección manual de programas para reinstalar. El CSV también permite editar la columna `Instalar`.
- Carpetas del perfil configuradas en `Config/config.json` (por defecto Escritorio, Documentos, Descargas, Imágenes, Videos y Música).
- Preferencias de algunas aplicaciones definidas en `Config/apps-manifest.json` (Chrome, Brave y OBS).
- Logs, resumen e inventario nativo de `winget` cuando está disponible.

El manifiesto es específico por aplicación. No todas las aplicaciones guardan preferencias en archivos fáciles de copiar. Algunas credenciales y cookies están cifradas por Windows y no funcionan después de formatear; revisa los avisos del manifiesto y usa la sincronización o exportación propia de cada programa.

## Uso recomendado

1. Copia esta carpeta al disco extraíble.
2. En el equipo anterior, ejecuta `DinTech-Backup.bat` y elige **4. BACKUP COMPLETO**. La salida queda en `Backups` junto al script, dentro del disco extraíble.
3. Abre `Inventario/Programas_instalados.csv` en la carpeta generada y revisa qué programas tienen `Instalar=si`. La selección interactiva ya marca los elegidos; puedes ajustar el CSV manualmente.
4. En Windows limpio, instala/actualiza App Installer para contar con `winget`, ejecuta el BAT desde el disco y usa **6. Instalar programas con winget**. Los programas sin identificador quedan listados en `Pendientes_manuales.csv`.
5. Usa **8. Restaurar datos desde un backup**, indica la carpeta exacta del respaldo y revisa la simulación y la lista antes de confirmar. La restauración combina archivos con el perfil actual; puede reemplazar archivos con el mismo nombre.

Cada ejecución crea una carpeta distinta con fecha, hora y nombre de equipo para evitar mezclar archivos de respaldos anteriores. Si ejecutas fases por separado, cada una genera su propia carpeta; para una migración completa usa la opción 4.

## Configuración

- `Config/config.json`: carpetas de usuario, ubicaciones de portables y exclusiones.
- `Config/apps-manifest.json`: rutas de preferencias, exclusiones de caché y avisos por aplicación.
- `Config/alias.csv`: equivalencias verificadas para resolver nombres de aplicaciones a identificadores de `winget`.

Mantén los datos de cada cliente en un directorio separado. El disco extraíble debe tener espacio suficiente y protección adecuada para los datos que contiene. No subas carpetas `Backups` a GitHub: incluyen archivos personales.

## Alcance actual

La restauración permite combinar carpetas del usuario y configuraciones cuyas rutas estén dentro del perfil actual de Windows. No clona Windows ni restaura perfiles completos, programas portables automáticamente, drivers, claves/secretos cifrados, bases de datos internas de aplicaciones ni proyectos que deban exportarse desde la aplicación. La lista de programas de `winget` ayuda a reinstalar, pero cada instalación debe revisarse.

`-Simular` evita copiar datos o instalar programas y muestra el plan; algunas fases pueden crear logs, inventarios o archivos auxiliares del respaldo.

