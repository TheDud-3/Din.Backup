@echo off
setlocal EnableExtensions
title DinTech Backup
cd /d "%~dp0"

if not exist "%~dp0Backup-Restore.ps1" (
    echo No encuentro Backup-Restore.ps1 en: %~dp0
    echo Este .bat tiene que estar en la misma carpeta que el script.
    pause
    exit /b 1
)

:menu
cls
echo ==================================================
echo    DinTech Backup
echo    Carpeta: %~dp0
echo ==================================================
echo.
echo    BACKUP (equipo viejo)
echo      1. Inventario de programas instalados
echo      2. Configuraciones de apps (Chrome, OBS...)
echo      3. Carpeta de usuario (Escritorio, Documentos...)
echo      4. BACKUP COMPLETO (1 + 2 + 3)
echo.
echo    RESTAURACION (equipo nuevo / formateado)
echo      5. Resolver WingetId de lo marcado
echo      6. Instalar programas con winget
echo.
echo      7. Abrir carpeta de backups
echo      8. Restaurar datos desde un backup
echo      0. Salir
echo.
set "op="
set /p "op=Elegi una opcion: "

set "fase="
set "preguntar=0"
if "%op%"=="1" (set "fase=Inventario")
if "%op%"=="2" (set "fase=Configs" & set "preguntar=1")
if "%op%"=="3" (set "fase=Usuario" & set "preguntar=1")
if "%op%"=="4" (set "fase=Backup"  & set "preguntar=1")
if "%op%"=="5" (set "fase=Resolver")
if "%op%"=="6" (set "fase=Instalar" & set "preguntar=1")
if "%op%"=="7" goto abrir
if "%op%"=="8" goto restaurar
if "%op%"=="0" exit /b
if not defined fase goto menu

set "extra="
if "%preguntar%"=="1" (
    echo.
    choice /c SN /m "Hacer solo una SIMULACION (no copia ni instala nada)"
    if errorlevel 2 (set "extra=") else (set "extra=-Simular")
)

echo.
echo Ejecutando: -Fase %fase% %extra%
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Backup-Restore.ps1" -Fase %fase% %extra%
echo.
pause
goto menu

:abrir
if not exist "%~dp0Backups" mkdir "%~dp0Backups"
start "" explorer "%~dp0Backups"
goto menu

:restaurar
echo.
set "backup="
set /p "backup=Arrastra aqui o escribe la carpeta del backup y pulsa Enter: "
if not defined backup goto menu
set "backup=%backup:"=%"
echo.
choice /c SN /m "Hacer solo una SIMULACION (no restaura archivos)"
if errorlevel 2 (set "extra=") else (set "extra=-Simular")
echo.
echo Ejecutando restauracion desde: "%backup%"
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Backup-Restore.ps1" -Fase Restaurar -CarpetaBackup "%backup%" %extra%
echo.
pause
goto menu
