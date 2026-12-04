#Requires -Version 5.1
<#
.SYNOPSIS
    DinTech-Backup - Inventario de programas (Fase 1) y reinstalacion con winget (Fase 7).

.DESCRIPTION
    -Fase Inventario (por defecto): solo LEE el sistema. No copia, no borra ni modifica nada del equipo.
    Genera en la carpeta del backup:
      - Programas_instalados.csv  (catalogo para la futura fase de instalacion)
      - winget-export.json        (export nativo de winget)
      - Inventario_log.txt

    Fuentes: registro de Windows (3 claves), winget, apps de la Store y
    programas portables (carpetas configurables en Config\config.json).

    -Fase Usuario: copia la carpeta de usuario (Escritorio, Documentos, Descargas,
    Imagenes, Videos, Musica y lo que agregues en config.json) con robocopy, y las
    carpetas de portables marcados que esten fuera del perfil. Deja logs.

    -Fase Configs: copia configuraciones de programas segun Config\apps-manifest.json
    (Chrome, Brave, OBS...) sin la cache, y genera Configs\_mapa.json para restaurar.

    -Fase Backup: corre Inventario + Configs + Usuario en orden sobre la misma carpeta.
    -Fase Restaurar: combina las carpetas de usuario y configuraciones del backup
    con el perfil actual, mostrando el plan y pidiendo confirmacion.

    -Fase Resolver: para lo marcado con Instalar=si que no tiene WingetId, busca
    candidatos con "winget search" (autocompleta coincidencias exactas y te deja
    elegir el resto en una ventana). Actualiza el CSV.

    -Fase Instalar: instala con winget todo lo marcado Instalar=si que tenga WingetId.
    Muestra el plan y pide confirmacion. Lo que no se puede instalar por winget
    (portables, sin ID) queda en Pendientes_manuales.csv.

.PARAMETER Destino
    Carpeta donde se crea Backups\<fecha>_<equipo>. Por defecto, junto al script
    (si el script esta en el disco extraible, el backup queda ahi).

.PARAMETER SinSeleccion
    No abre la ventana para tildar que reinstalar (util para correrlo sin interfaz).

.PARAMETER CarpetaBackup
    Carpeta de backup a usar en Inventario/Usuario/Configs/Restaurar. Si no se
    indica al crear un backup, se crea una carpeta unica por fecha, hora y equipo.

.PARAMETER Si
    No pide confirmacion antes de copiar (Usuario/Configs).

.PARAMETER Csv
    Ruta del Programas_instalados.csv a usar en Resolver/Instalar. Si no se indica,
    se usa el mas reciente que haya dentro de -Destino.

.PARAMETER Simular
    Con -Fase Instalar: muestra el plan y no instala nada.

.PARAMETER MostrarTodo
    Por defecto la ventana oculta runtimes/componentes de sistema y programas de
    otros discos (el CSV siempre guarda TODO). Con este switch se muestra todo.

.EXAMPLE
    .\Backup-Restore.ps1
.EXAMPLE
    .\Backup-Restore.ps1 -Destino E:\Backups -SinSeleccion
#>
[CmdletBinding()]
param(
    [ValidateSet('Inventario', 'Resolver', 'Instalar', 'Usuario', 'Configs', 'Backup', 'Restaurar')]
    [string]$Fase = 'Inventario',
    [string]$Destino,
    [string]$ConfigPath,
    [switch]$SinSeleccion,
    [switch]$MostrarTodo,
    [string]$Csv,
    [switch]$Simular,
    [string]$CarpetaBackup,
    [switch]$Si
)

$ErrorActionPreference = 'Continue'

# Carpeta donde vive este script (con respaldo por si $PSScriptRoot viene vacio)
$Raiz = $PSScriptRoot
if (-not $Raiz -and $MyInvocation.MyCommand.Path) { $Raiz = Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $Raiz) { $Raiz = (Get-Location).Path }
if (-not $Destino)    { $Destino    = Join-Path $Raiz 'Backups' }
if (-not $ConfigPath) { $ConfigPath = Join-Path $Raiz 'Config\config.json' }

# ---------------------------------------------------------------- utilidades
function Test-Admin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
            [Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Write-Paso {
    param([string]$Texto)
    $linea = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Texto
    Write-Host $linea -ForegroundColor Cyan
    if ($script:LogPath) { Add-Content -Path $script:LogPath -Value $linea -Encoding UTF8 }
}

function Normalizar {
    param([string]$Texto)
    if (-not $Texto) { return '' }
    ($Texto.ToLower() -replace '[^a-z0-9]', '')
}

function Get-Config {
    $defecto = [ordered]@{
        carpetasPortables      = @('C:\Tools', 'C:\Portables', 'C:\Apps', '%USERPROFILE%\Desktop')
        excluirExe             = @('unins', 'uninstall', 'setup', 'update', 'crash', 'redist', 'helper')
        carpetasUsuario        = @('Desktop', 'Documents', 'Downloads', 'Pictures', 'Videos', 'Music')
        archivosUsuario        = @('.gitconfig')
        excluirDirsUsuario     = @('node_modules')
        excluirArchivosUsuario = @('Thumbs.db', 'desktop.ini')
    }
    $cfg = $null
    if (Test-Path $ConfigPath) {
        try { $cfg = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json }
        catch { Write-Warning "No pude leer $ConfigPath ($($_.Exception.Message)). Uso valores por defecto." }
    } else {
        Write-Warning "No existe $ConfigPath. Uso valores por defecto."
    }
    if (-not $cfg) { $cfg = [pscustomobject]@{} }
    foreach ($k in $defecto.Keys) {
        if (-not $cfg.PSObject.Properties[$k]) { $cfg | Add-Member -NotePropertyName $k -NotePropertyValue $defecto[$k] }
    }
    return $cfg
}

function Get-Tipo {
    param($Nombre, $Ruta)
    $n = "$Nombre"; $r = "$Ruta"
    if ($n -match '(?i)redistributable|visual c\+\+|windowsappruntime|winappruntime|ui\.xaml|\.net native|vclibs|desktop runtime|xna framework|^directx|^openal|physx|windows sdk|vs_coreeditorfonts|application compatibility|visual studio installer|package manager|instalador de aplicaci|extensi.n|extension|host de la experiencia|servicios de juegos|game bar|xbox|webexperience|web experience|paquete de experiencia|speech pack|handwriting|^ink\.|officepushnotifications|actionsserver|gameinput|uxp webview|creative alchemy|eax4|punkbuster|wildtangent|shockwave|flash player') { return 'Runtime/Sistema' }
    if (($r -like '*obs-studio*' -or $n -match '(?i)\bobs\b|obs-') -and $n -ne 'OBS Studio') { return 'Plugin OBS' }
    if ($n -match '(?i)driver|controlador|chipset|npcap|vbcable|pawnio|bonjour|apple application support|kinoni') { return 'Driver/Servicio' }
    if ($r -match '(?i)steamapps|\\games\\|[\\/]ea games|ea sports|gog games|gog\.com|konami|codemasters|black ?bean|atari|magipacks|[\\/]thq[\\/]|\\gta') { return 'Juego' }
    return 'Programa'
}

function Get-Disco {
    param($Ruta)
    if ("$Ruta" -match '^\W*([A-Za-z]):') { return $Matches[1].ToUpper() }
    return ''
}

function New-Fila {
    param($Nombre, $Version, $Editor, $Origen, $WingetId = '', $Ruta = '')
    [pscustomobject][ordered]@{
        Nombre    = $Nombre
        Version   = $Version
        Editor    = $Editor
        Origen    = $Origen
        Tipo      = (Get-Tipo $Nombre $Ruta)
        Disco     = (Get-Disco $Ruta)
        WingetId  = $WingetId
        Categoria = ''
        Instalar  = ''
        Ruta      = $Ruta
    }
}

# ------------------------------------------------------------- fuentes
function Get-ProgramasRegistro {
    $claves = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($c in $claves) {
        Get-ItemProperty -Path $c -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -and -not $_.SystemComponent -and -not $_.ParentKeyName } |
            ForEach-Object {
                New-Fila -Nombre $_.DisplayName.Trim() -Version $_.DisplayVersion `
                         -Editor $_.Publisher -Origen 'Registro' -Ruta $_.InstallLocation
            }
    }
}

function Get-ProgramasWinget {
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Write-Warning 'winget no esta disponible en este equipo. Se omite.'
        return @()
    }
    $prev = [Console]::OutputEncoding
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    $lineas = & winget list --accept-source-agreements 2>$null
    [Console]::OutputEncoding = $prev

    $idx = -1
    for ($k = 0; $k -lt $lineas.Count; $k++) {
        if ($lineas[$k] -match '^(Name|Nombre)\s+Id\s+') { $idx = $k; break }
    }
    if ($idx -lt 0) {
        Write-Warning 'No pude interpretar la salida de "winget list". Se omite.'
        return @()
    }
    $h      = $lineas[$idx]
    $posId  = ([regex]::Match($h, '\sId\s')).Index + 1
    $posVer = ([regex]::Match($h, '\s(Version|Versi.n)\s')).Index + 1

    $res = @()
    for ($k = $idx + 2; $k -lt $lineas.Count; $k++) {
        $l = $lineas[$k]
        if (-not $l -or $l.Length -le $posVer) { continue }
        $nombre = $l.Substring(0, $posId).Trim()
        $id     = $l.Substring($posId, $posVer - $posId).Trim()
        $ver    = ($l.Substring($posVer).Trim() -split '\s+')[0]
        if ($nombre -and $id) {
            $res += [pscustomobject]@{ Nombre = $nombre; Id = $id; Version = $ver }
        }
    }
    return $res
}

function Get-AppsStore {
    $params = @{ ErrorAction = 'SilentlyContinue' }
    if (Test-Admin) { $params.AllUsers = $true }
    Get-AppxPackage @params |
        Where-Object { -not $_.IsFramework -and -not $_.NonRemovable -and $_.SignatureKind -eq 'Store' } |
        Sort-Object Name -Unique
}

function Get-Portables {
    param($Cfg)
    foreach ($carpeta in $Cfg.carpetasPortables) {
        $raiz = [Environment]::ExpandEnvironmentVariables($carpeta)
        if (-not (Test-Path $raiz)) { continue }
        $exes = Get-ChildItem -Path $raiz -Filter *.exe -Depth 1 -File -ErrorAction SilentlyContinue |
            Where-Object {
                $n = $_.BaseName.ToLower()
                -not ($Cfg.excluirExe | Where-Object { $n -like "*$($_.ToLower())*" })
            }
        foreach ($g in ($exes | Group-Object DirectoryName)) {
            $dir = $g.Name
            if ($dir.TrimEnd('\') -ieq $raiz.TrimEnd('\')) {
                # exe suelto directamente en la carpeta raiz: una fila por exe
                foreach ($e in $g.Group) {
                    New-Fila -Nombre $e.BaseName -Version $e.VersionInfo.ProductVersion `
                             -Editor $e.VersionInfo.CompanyName -Origen 'Portable' -Ruta $e.FullName
                }
            } else {
                # carpeta de una app: UNA fila por carpeta (evita 30 filas de scrcpy, Shotcut, etc.)
                $principal = $g.Group | Sort-Object Length -Descending | Select-Object -First 1
                New-Fila -Nombre (Split-Path $dir -Leaf) -Version $principal.VersionInfo.ProductVersion `
                         -Editor $principal.VersionInfo.CompanyName -Origen 'Portable' -Ruta $dir
            }
        }
    }
}

# ---------------------------------------------------------------- Fase 1
function Invoke-Inventario {
    param([string]$Carpeta)

    $cfg = Get-Config

    Write-Paso 'Leyendo registro de Windows (64 bits, 32 bits y usuario)...'
    $registro = @(Get-ProgramasRegistro)
    Write-Paso "  $($registro.Count) entradas"

    Write-Paso 'Leyendo winget list...'
    $wg = @(Get-ProgramasWinget)
    Write-Paso "  $($wg.Count) entradas"

    Write-Paso 'Exportando winget-export.json...'
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        & winget export -o (Join-Path $Carpeta 'winget-export.json') --accept-source-agreements 2>&1 | Out-Null
    }

    # Mapa de winget por nombre normalizado
    $mapaWg = @{}
    foreach ($w in $wg) {
        $k = Normalizar $w.Nombre
        if ($k -and -not $mapaWg.ContainsKey($k)) { $mapaWg[$k] = $w }
    }

    # Registro (sin duplicados) + cruce con winget para completar WingetId
    $filas  = New-Object System.Collections.ArrayList
    $vistos = @{}
    $usados = @{}
    foreach ($r in $registro) {
        $clave = (Normalizar $r.Nombre) + '|' + $r.Version
        if ($vistos.ContainsKey($clave)) { continue }
        $vistos[$clave] = $true
        $k = Normalizar $r.Nombre
        if ($mapaWg.ContainsKey($k)) {
            $usados[$k] = $true
            $id = $mapaWg[$k].Id
            if ($id -notmatch '^(ARP|MSIX)\\') { $r.WingetId = $id }
        }
        [void]$filas.Add($r)
    }

    # Entradas de winget que el registro no tenia (Store y otras)
    $idsMsix = @()
    foreach ($w in $wg) {
        $k = Normalizar $w.Nombre
        if ($usados.ContainsKey($k) -or $vistos.ContainsKey($k + '|' + $w.Version)) { continue }
        if ($w.Id -match '^ARP\\') { continue }
        if ($w.Id -match '^MSIX\\') {
            $idsMsix += $w.Id
            [void]$filas.Add((New-Fila -Nombre $w.Nombre -Version $w.Version -Editor '' -Origen 'Store'))
        } else {
            [void]$filas.Add((New-Fila -Nombre $w.Nombre -Version $w.Version -Editor '' -Origen 'Winget' -WingetId $w.Id))
        }
    }

    Write-Paso 'Leyendo apps de la Microsoft Store...'
    $nStore = 0
    foreach ($p in (Get-AppsStore)) {
        if ($p.Name -like 'Microsoft.Windows*' -or $p.Name -like 'Windows.*') { continue }
        if ($idsMsix | Where-Object { $_ -like "*$($p.Name)*" }) { continue }
        [void]$filas.Add((New-Fila -Nombre $p.Name -Version $p.Version -Editor $p.Publisher -Origen 'Store'))
        $nStore++
    }
    Write-Paso "  $nStore apps de Store adicionales"

    Write-Paso 'Buscando programas portables...'
    $portables = @(Get-Portables -Cfg $cfg)
    foreach ($p in $portables) { [void]$filas.Add($p) }
    Write-Paso "  $($portables.Count) ejecutables portables"

    $inventario = @($filas | Sort-Object Nombre, Version -Unique)
    $csv = Join-Path $Carpeta 'Programas_instalados.csv'
    $inventario | Export-Csv -Path $csv -NoTypeInformation -Encoding UTF8
    Write-Paso "CSV generado: $csv ($($inventario.Count) filas)"

    $sinId = @($inventario | Where-Object { -not $_.WingetId -and $_.Origen -in 'Registro', 'Portable' }).Count
    Write-Paso "Sin WingetId (se resuelven en la fase de instalacion): $sinId"

    if (-not $SinSeleccion) {
        $vista = $inventario
        if (-not $MostrarTodo) {
            $vista = @($inventario | Where-Object {
                $_.Tipo -ne 'Runtime/Sistema' -and ($_.Disco -eq '' -or $_.Disco -eq 'C')
            })
            Write-Paso "Ventana: $($vista.Count) de $($inventario.Count) filas (ocultos: runtimes/sistema y programas de otros discos; usa -MostrarTodo para verlos)."
        }
        Write-Paso 'Abriendo ventana de seleccion: tilda lo que queres reinstalar y apreta Aceptar.'
        $sel = $vista | Out-GridView -Title 'Inventario: selecciona que reinstalar (Ctrl+click / Shift+click)' -PassThru
        if ($sel) {
            foreach ($s in $sel) { $s.Instalar = 'si' }
            $inventario | Export-Csv -Path $csv -NoTypeInformation -Encoding UTF8
            Write-Paso "Marcados para instalar: $(@($sel).Count). CSV actualizado."
        } else {
            Write-Paso 'No marcaste nada. Podes editar la columna Instalar del CSV mas tarde.'
        }
    }
}

# ------------------------------------------------- Fase 2 y 3: Usuario + Configs
function Add-Resumen {
    param([string]$Carpeta, [string]$Linea)
    Add-Content -Path (Join-Path $Carpeta 'RESUMEN.txt') -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), $Linea) -Encoding UTF8
}

function Get-TamanoBytes {
    param([string]$Ruta)
    if (Test-Path $Ruta -PathType Leaf) { return [long](Get-Item $Ruta -Force).Length }
    $m = Get-ChildItem -Path $Ruta -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum
    if ($m.Sum) { return [long]$m.Sum } else { return 0 }
}

function Get-EspacioLibre {
    param([string]$Ruta)
    try {
        $unidad = Split-Path -ErrorAction Stop -Qualifier (Resolve-Path -LiteralPath (Split-Path $Ruta -Parent) -ErrorAction Stop).Path
        return (New-Object System.IO.DriveInfo($unidad)).AvailableFreeSpace
    } catch { return $null }
}

function Invoke-Robocopy {
    # Devuelve el codigo de salida de robocopy (0-7 = correcto, 8 o mas = hubo errores)
    param([string]$Origen, [string]$Destino, [string[]]$ExcluirDirs, [string[]]$ExcluirArchivos, [string]$Log)
    if ($Origen.Length -gt 3) { $Origen = $Origen.TrimEnd('\') }
    $a = @($Origen, $Destino, '/E', '/XJ', '/R:1', '/W:1', '/COPY:DAT', '/DCOPY:DAT', '/MT:8',
           '/NFL', '/NDL', '/NP', '/NJH', "/LOG+:$Log", '/TEE')
    if ($Simular) { $a += '/L' }
    if ($ExcluirDirs)     { $a += '/XD'; $a += $ExcluirDirs }
    if ($ExcluirArchivos) { $a += '/XF'; $a += $ExcluirArchivos }
    & robocopy @a | Out-Host
    return $LASTEXITCODE
}

function Get-TextoRobocopy {
    param([int]$Codigo)
    if ($Codigo -lt 8) { return 'OK' } else { return "CON ERRORES (codigo $Codigo, ver log)" }
}

function Invoke-Usuario {
    param([string]$Carpeta)
    $cfg    = Get-Config
    $perfil = $env:USERPROFILE
    $base   = Join-Path $Carpeta 'Usuario'
    $logs   = Join-Path $Carpeta 'Logs'
    New-Item -ItemType Directory -Path $base, $logs -Force | Out-Null

    # 1) carpetas del perfil
    $plan = @()
    foreach ($n in $cfg.carpetasUsuario) {
        $o = Join-Path $perfil $n
        if (Test-Path $o -PathType Container) {
            Write-Paso "Midiendo $n ..."
            $plan += [pscustomobject]@{ Nombre = $n; Origen = $o; Destino = (Join-Path $base $n); Bytes = (Get-TamanoBytes $o); Tipo = 'Perfil' }
        } else { Write-Paso "No existe $o (se omite)" }
    }

    # 2) portables marcados que viven FUERA del perfil (los del Escritorio ya van en el perfil)
    $csvInv = Join-Path $Carpeta 'Inventario\Programas_instalados.csv'
    if (Test-Path $csvInv) {
        $port = @(Import-Csv -Path $csvInv -Encoding UTF8 | Where-Object {
            $_.Origen -eq 'Portable' -and $_.Instalar -eq 'si' -and $_.Ruta -and
            -not $_.Ruta.StartsWith($perfil, [StringComparison]::OrdinalIgnoreCase) })
        foreach ($x in $port) {
            if (Test-Path $x.Ruta) {
                $plan += [pscustomobject]@{ Nombre = $x.Nombre; Origen = $x.Ruta
                    Destino = (Join-Path (Join-Path $Carpeta 'Portables') ($x.Nombre -replace '[\\/:*?"<>|]', '_'))
                    Bytes = (Get-TamanoBytes $x.Ruta); Tipo = 'Portable' }
            }
        }
    }
    if ($plan.Count -eq 0) { Write-Paso 'No hay nada para copiar.'; return }

    $total = ($plan | Measure-Object Bytes -Sum).Sum
    Write-Paso 'Plan de copia:'
    foreach ($x in $plan) { Write-Host ('   {0,-10} {1,-28} {2,9:N2} GB' -f $x.Tipo, $x.Nombre, ($x.Bytes / 1GB)) }
    Write-Paso ('Total estimado: {0:N2} GB' -f ($total / 1GB))
    $libre = Get-EspacioLibre $base
    if ($null -ne $libre) {
        Write-Paso ('Espacio libre en destino: {0:N2} GB' -f ($libre / 1GB))
        if ($total -gt $libre * 0.98 -and -not $Simular) { throw 'No hay espacio suficiente en el destino para este backup.' }
    }
    if (-not $Simular -and -not $Si) {
        if ((Read-Host 'Copiar ahora? (s/n)') -notmatch '^[sSyY]') { Write-Paso 'Cancelado.'; return }
    }

    $i = 0
    foreach ($x in $plan) {
        $i++
        Write-Paso "[$i/$($plan.Count)] Copiando $($x.Nombre) ($('{0:N2}' -f ($x.Bytes / 1GB)) GB)..."
        $log = Join-Path $logs ('Usuario_' + ($x.Nombre -replace '[\\/:*?"<>|]', '_') + '.log')
        if (Test-Path $x.Origen -PathType Leaf) {
            if (-not $Simular) {
                try {
                    New-Item -ItemType Directory -Path $x.Destino -Force -ErrorAction Stop | Out-Null
                    Copy-Item -LiteralPath $x.Origen -Destination $x.Destino -Force -ErrorAction Stop
                    $r = 'OK'
                } catch { $r = "CON ERRORES ($($_.Exception.Message))" }
            } else {
                $r = 'SIMULACION'
            }
        } else {
            $cod = Invoke-Robocopy -Origen $x.Origen -Destino $x.Destino -ExcluirDirs $cfg.excluirDirsUsuario -ExcluirArchivos $cfg.excluirArchivosUsuario -Log $log
            $r = Get-TextoRobocopy $cod
        }
        Write-Paso "   -> $r"
        Add-Resumen -Carpeta $Carpeta -Linea ("Usuario/{0}: {1:N2} GB, {2}{3}" -f $x.Nombre, ($x.Bytes / 1GB), $r, $(if ($Simular) { ' (simulacion)' } else { '' }))
    }

    # 3) archivos sueltos del perfil (.gitconfig, etc.)
    foreach ($f in $cfg.archivosUsuario) {
        $o = Join-Path $perfil $f
        if (Test-Path $o -PathType Leaf) {
            if (-not $Simular) {
                $d = Join-Path $base '_archivos'
                New-Item -ItemType Directory -Path $d -Force | Out-Null
                Copy-Item -LiteralPath $o -Destination $d -Force
            }
            Write-Paso "Archivo copiado: $f"
            Add-Resumen -Carpeta $Carpeta -Linea "Usuario/_archivos/$f copiado"
        }
    }
    Write-Paso "Logs de robocopy en: $logs"
}

function Invoke-Configs {
    param([string]$Carpeta)
    $mpath = Join-Path $Raiz 'Config\apps-manifest.json'
    if (-not (Test-Path $mpath)) { throw "No encuentro el manifiesto: $mpath" }
    $m    = Get-Content $mpath -Raw -Encoding UTF8 | ConvertFrom-Json
    $base = Join-Path $Carpeta 'Configs'
    $logs = Join-Path $Carpeta 'Logs'
    New-Item -ItemType Directory -Path $base, $logs -Force | Out-Null
    $mapa = @()

    foreach ($app in $m.apps) {
        if ($app.activo -eq $false) { continue }
        Write-Paso "== $($app.nombre)"
        if ($app.aviso) { Write-Host "   AVISO: $($app.aviso)" -ForegroundColor Yellow }
        if (-not $app.rutas) { Add-Resumen -Carpeta $Carpeta -Linea "Configs/$($app.nombre): solo aviso (nada copiado)"; continue }

        if ($app.proceso) {
            $procs = @(Get-Process -Name $app.proceso -ErrorAction SilentlyContinue)
            if ($procs.Count -gt 0) {
                if ($Simular) {
                    Write-Warning "   $($app.nombre) esta abierto (en una copia real te preguntaria si cerrarlo)."
                } else {
                    if ((Read-Host "   $($app.nombre) esta abierto. Cerrarlo ahora? (s/n)") -match '^[sSyY]') {
                        $procs | Stop-Process -Force -ErrorAction SilentlyContinue
                        Start-Sleep -Seconds 2
                    } else {
                        Write-Paso '   se omite esta app'
                        Add-Resumen -Carpeta $Carpeta -Linea "Configs/$($app.nombre): OMITIDA (estaba abierta)"
                        continue
                    }
                }
            }
        }

        foreach ($ruta in $app.rutas) {
            $orig = [Environment]::ExpandEnvironmentVariables($ruta.origen)
            if (-not (Test-Path $orig)) { Write-Paso "   no existe: $orig (se omite)"; continue }
            $etq  = $ruta.etiqueta
            if (-not $etq) { $etq = Split-Path $orig -Leaf }
            $dest = Join-Path (Join-Path $base $app.nombre) $etq
            $bytes = Get-TamanoBytes $orig
            Write-Paso ("   copiando {0} ({1:N2} GB)..." -f $ruta.origen, ($bytes / 1GB))
            $xd = [string[]]@($ruta.excluirDirs | Where-Object { $_ })
            $xf = [string[]]@($ruta.excluirArchivos | Where-Object { $_ })
            $log = Join-Path $logs ('Config_' + ($app.nombre -replace '[\\/:*?"<>|\s]', '_') + '_' + $etq + '.log')
            if (Test-Path $orig -PathType Leaf) {
                if (-not $Simular) {
                    try {
                        New-Item -ItemType Directory -Path $dest -Force -ErrorAction Stop | Out-Null
                        Copy-Item -LiteralPath $orig -Destination $dest -Force -ErrorAction Stop
                        $r = 'OK'
                    } catch { $r = "CON ERRORES ($($_.Exception.Message))" }
                } else {
                    $r = 'SIMULACION'
                }
            } else {
                $cod = Invoke-Robocopy -Origen $orig -Destino $dest -ExcluirDirs $xd -ExcluirArchivos $xf -Log $log
                $r = Get-TextoRobocopy $cod
            }
            Write-Paso "   -> $r"
            $mapa += [pscustomobject]@{
                App    = $app.nombre
                Origen = $ruta.origen
                Backup = ('Configs\{0}\{1}' -f $app.nombre, $etq)
                Tipo   = $(if (Test-Path $orig -PathType Leaf) { 'archivo' } else { 'carpeta' })
                NombreArchivo = $(if (Test-Path $orig -PathType Leaf) { Split-Path $orig -Leaf } else { '' })
            }
            Add-Resumen -Carpeta $Carpeta -Linea ("Configs/{0}/{1}: {2:N2} GB, {3}{4}" -f $app.nombre, $etq, ($bytes / 1GB), $r, $(if ($Simular) { ' (simulacion)' } else { '' }))
        }
    }
    if (-not $Simular -and $mapa.Count -gt 0) {
        $mapa | ConvertTo-Json | Set-Content -Path (Join-Path $base '_mapa.json') -Encoding UTF8
        Write-Paso "Mapa de restauracion: $(Join-Path $base '_mapa.json')"
    }
}

# --------------------------------------------------------------- Restauracion
function Test-RutaDentroDe {
    param([string]$Ruta, [string]$RaizPermitida)
    try {
        $r = [IO.Path]::GetFullPath($Ruta).TrimEnd('\')
        $b = [IO.Path]::GetFullPath($RaizPermitida).TrimEnd('\')
        return $r.Equals($b, [StringComparison]::OrdinalIgnoreCase) -or
            $r.StartsWith($b + '\', [StringComparison]::OrdinalIgnoreCase)
    } catch { return $false }
}

function Invoke-Restaurar {
    param([string]$Carpeta)
    if (-not (Test-Path -LiteralPath $Carpeta -PathType Container)) {
        throw "No existe la carpeta del backup: $Carpeta"
    }

    $perfil = [IO.Path]::GetFullPath($env:USERPROFILE)
    $planes = New-Object System.Collections.ArrayList
    $baseUsuario = Join-Path $Carpeta 'Usuario'
    if (Test-Path -LiteralPath $baseUsuario -PathType Container) {
        Get-ChildItem -LiteralPath $baseUsuario -Directory -Force | Where-Object {
            $_.Name -ne '_archivos' -and -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)
        } | ForEach-Object {
            [void]$planes.Add([pscustomobject]@{ Tipo='Carpeta de usuario'; Nombre=$_.Name; Origen=$_.FullName; Destino=(Join-Path $perfil $_.Name) })
        }
        $sueltos = Join-Path $baseUsuario '_archivos'
        if (Test-Path -LiteralPath $sueltos -PathType Container) {
            Get-ChildItem -LiteralPath $sueltos -File -Force | Where-Object {
                -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)
            } | ForEach-Object {
                [void]$planes.Add([pscustomobject]@{ Tipo='Archivo de usuario'; Nombre=$_.Name; Origen=$_.FullName; Destino=(Join-Path $perfil $_.Name) })
            }
        }
    }

    $mapaPath = Join-Path (Join-Path $Carpeta 'Configs') '_mapa.json'
    if (Test-Path -LiteralPath $mapaPath -PathType Leaf) {
        try { $mapa = @(Get-Content -LiteralPath $mapaPath -Raw -Encoding UTF8 | ConvertFrom-Json) }
        catch { throw "No se pudo leer el mapa de configuraciones: $($_.Exception.Message)" }
        $baseConfigs = [IO.Path]::GetFullPath((Join-Path $Carpeta 'Configs'))
        foreach ($m in $mapa) {
            $destino = [Environment]::ExpandEnvironmentVariables([string]$m.Origen)
            if (-not (Test-RutaDentroDe -Ruta $destino -RaizPermitida $perfil)) {
                Write-Warning "Destino de configuracion fuera del perfil actual; se omite: $destino"
                continue
            }
            $rel = [string]$m.Backup
            if (-not $rel -or [IO.Path]::IsPathRooted($rel)) { Write-Warning 'Entrada de mapa invalida; se omite.'; continue }
            $origen = [IO.Path]::GetFullPath((Join-Path $Carpeta $rel))
            if (-not (Test-RutaDentroDe -Ruta $origen -RaizPermitida $baseConfigs) -or -not (Test-Path -LiteralPath $origen)) {
                Write-Warning "Ruta de datos invalida o inexistente en el backup; se omite: $rel"
                continue
            }
            if ($m.Tipo -eq 'archivo') {
                $nombreArchivo = [string]$m.NombreArchivo
                if (-not $nombreArchivo -or $nombreArchivo -match '[\\/:*?"<>|]') {
                    $f = Get-ChildItem -LiteralPath $origen -File -Force | Select-Object -First 1
                    if (-not $f) { continue }
                    $nombreArchivo = $f.Name
                }
                $origenArchivo = Join-Path $origen $nombreArchivo
                if (-not (Test-Path -LiteralPath $origenArchivo -PathType Leaf)) { continue }
                $destino = Join-Path $destino $nombreArchivo
                $origen = $origenArchivo
            }
            [void]$planes.Add([pscustomobject]@{ Tipo="Configuracion: $($m.App)"; Nombre=$m.App; Origen=$origen; Destino=$destino; Modo=$m.Tipo })
        }
    }

    if ($planes.Count -eq 0) { Write-Paso 'No encontre carpetas o configuraciones restaurables en este backup.'; return }
    Write-Paso "Restauracion para el perfil $perfil"
    Write-Paso 'Se combinaran los datos con los existentes; los archivos con el mismo nombre pueden reemplazarse.'
    foreach ($p in $planes) { Write-Host ('   {0,-28} {1} -> {2}' -f $p.Tipo, $p.Origen, $p.Destino) }
    if ($Simular) { Write-Paso 'Modo -Simular: no se modifico ningun archivo.'; return }
    if (-not $Si -and (Read-Host 'Restaurar estos datos ahora? (s/n)') -notmatch '^[sSyY]') { Write-Paso 'Cancelado.'; return }

    $resultados = New-Object System.Collections.ArrayList
    foreach ($p in $planes) {
        try {
            if ($p.Modo -eq 'archivo' -or $p.Tipo -eq 'Archivo de usuario') {
                $parent = Split-Path -Parent $p.Destino
                New-Item -ItemType Directory -Path $parent -Force | Out-Null
                Copy-Item -LiteralPath $p.Origen -Destination $p.Destino -Force -ErrorAction Stop
            } else {
                $null = New-Item -ItemType Directory -Path $p.Destino -Force
                $log = Join-Path (Join-Path $Carpeta 'Logs') ('Restaurar_' + ($p.Nombre -replace '[\\/:*?"<>|]', '_') + '.log')
                $null = New-Item -ItemType Directory -Path (Split-Path -Parent $log) -Force
                $cod = Invoke-Robocopy -Origen $p.Origen -Destino $p.Destino -ExcluirDirs @() -ExcluirArchivos @() -Log $log
                if ($cod -ge 8) { throw "Robocopy devolvio codigo $cod" }
            }
            [void]$resultados.Add([pscustomobject]@{ Elemento=$p.Tipo; Destino=$p.Destino; Resultado='OK' })
        } catch {
            [void]$resultados.Add([pscustomobject]@{ Elemento=$p.Tipo; Destino=$p.Destino; Resultado="ERROR: $($_.Exception.Message)" })
        }
    }
    $resultadoPath = Join-Path $Carpeta 'Resultado_restauracion.csv'
    $resultados | Export-Csv -LiteralPath $resultadoPath -NoTypeInformation -Encoding UTF8
    $fallos = @($resultados | Where-Object { $_.Resultado -ne 'OK' }).Count
    Write-Paso "Restauracion terminada: $(@($resultados).Count - $fallos) correctos, $fallos con error. Detalle: $resultadoPath"
}

# ------------------------------------------------- Fase 7: Resolver + Instalar
function Convert-TablaWinget {
    # Interpreta la tabla de texto de "winget search/list" por posiciones de columna.
    param([string[]]$Lineas)
    $idx = -1
    for ($k = 0; $k -lt $Lineas.Count; $k++) {
        if ($Lineas[$k] -match '^(Name|Nombre)\s+Id\s+') { $idx = $k; break }
    }
    if ($idx -lt 0) { return @() }
    $pos = @([regex]::Matches($Lineas[$idx], '\S+') | ForEach-Object { $_.Index })
    $res = @()
    for ($k = $idx + 2; $k -lt $Lineas.Count; $k++) {
        $l = $Lineas[$k]
        if (-not $l -or $l.Length -le $pos[1]) { continue }
        $cols = @()
        for ($c = 0; $c -lt $pos.Count; $c++) {
            $ini = $pos[$c]
            if ($ini -ge $l.Length) { $cols += ''; continue }
            if ($c -lt $pos.Count - 1) { $fin = [Math]::Min($pos[$c + 1], $l.Length) } else { $fin = $l.Length }
            $cols += $l.Substring($ini, $fin - $ini).Trim()
        }
        if ($cols[0] -and $cols[1]) {
            $res += [pscustomobject]@{
                Nombre = $cols[0]; Id = $cols[1]; Version = $cols[2]; Fuente = $cols[$cols.Count - 1]
            }
        }
    }
    return $res
}

function Get-NombreBusqueda {
    param([string]$Nombre)
    $q = $Nombre
    $q = $q -replace '(?i)\s+version\s+.*$', ''
    $q = $q -replace '\(.*?\)', ''
    $q = $q -replace '(?i)\s+v?\d+(\.\d+)+.*$', ''
    $q = $q -replace '\s+-\s+.*$', ''
    return $q.Trim()
}

function Get-CsvInventario {
    if ($Csv) {
        if (-not (Test-Path $Csv)) { throw "No existe el CSV: $Csv" }
        return (Resolve-Path $Csv).Path
    }
    $c = Get-ChildItem -Path $Destino -Filter Programas_instalados.csv -Recurse -File -ErrorAction SilentlyContinue |
         Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $c) { throw "No encontre Programas_instalados.csv dentro de $Destino. Usa -Csv <ruta>." }
    return $c.FullName
}

function Set-Utf8Consola {
    $script:EncPrevio = [Console]::OutputEncoding
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
}
function Restore-Consola { if ($script:EncPrevio) { [Console]::OutputEncoding = $script:EncPrevio } }

function Invoke-Resolver {
    param([string]$CsvPath)
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw 'winget no esta disponible en este equipo.' }
    $filas = @(Import-Csv -Path $CsvPath -Encoding UTF8)
    $pend  = @($filas | Where-Object {
        $_.Instalar -eq 'si' -and -not $_.WingetId -and $_.Origen -ne 'Portable' -and $_.Tipo -ne 'Juego'
    })
    if ($pend.Count -eq 0) { Write-Paso 'No hay filas marcadas sin WingetId. Nada que resolver.'; return }

    Copy-Item $CsvPath ($CsvPath + '.bak') -Force
    Write-Paso "Buscando en winget $($pend.Count) programas marcados sin WingetId (puede tardar unos minutos)..."
    $cand = New-Object System.Collections.ArrayList
    $auto = 0
    $aliasPath = Join-Path $Raiz 'Config\alias.csv'
    $alias = @()
    if (Test-Path $aliasPath) { $alias = @(Import-Csv -Path $aliasPath -Encoding UTF8) }
    Set-Utf8Consola
    for ($i = 0; $i -lt $pend.Count; $i++) {
        $p = $pend[$i]
        $q = Get-NombreBusqueda $p.Nombre
        Write-Progress -Activity 'winget search' -Status "$($i + 1)/$($pend.Count): $q" -PercentComplete (100 * ($i + 1) / $pend.Count)
        if (-not $q) { continue }
        $hit = $null
        foreach ($a in $alias) { if ($p.Nombre -like $a.Patron) { $hit = $a; break } }
        if ($hit) {
            $p.WingetId = $hit.WingetId; $auto++
            Write-Paso "  alias: $($p.Nombre) -> $($hit.WingetId)"
            continue
        }
        $lineas = & winget search --name $q --accept-source-agreements 2>$null
        $res = @(Convert-TablaWinget $lineas | Select-Object -First 6)
        $exacto = @($res | Where-Object { (Normalizar $_.Nombre) -eq (Normalizar $q) -and $_.Fuente -match '(?i)^winget$' })
        if ($exacto.Count -eq 1) {
            $p.WingetId = $exacto[0].Id
            $auto++
            Write-Paso "  auto: $($p.Nombre) -> $($exacto[0].Id)"
            continue
        }
        $tok = Normalizar (($q -split '\s+')[0])
        if ($tok.Length -ge 3) {
            $res = @($res | Where-Object { (Normalizar $_.Nombre).Contains($tok) -or (Normalizar $_.Id).Contains($tok) })
        }
        foreach ($r in $res) {
            [void]$cand.Add([pscustomobject]@{
                Fila = $i; Programa = $p.Nombre; Candidato = $r.Nombre; Id = $r.Id; Version = $r.Version; Fuente = $r.Fuente })
        }
    }
    Restore-Consola
    Write-Progress -Activity 'winget search' -Completed
    Write-Paso "Autocompletados (alias + coincidencia exacta en winget): $auto"

    if ($cand.Count -gt 0 -and -not $SinSeleccion) {
        Write-Paso 'Ventana de candidatos: selecciona SOLO la coincidencia correcta de cada programa (uno por programa) y apreta Aceptar. Lo que no selecciones queda sin ID.'
        $sel = $cand | Out-GridView -Title 'Candidatos de winget: elegi el correcto para cada programa' -PassThru
        if ($sel) { Write-Paso "Seleccionados en la ventana: $(@($sel).Count)" }
        else { Write-Paso 'No se selecciono nada (recorda apretar Aceptar; cerrar la ventana con la X descarta la seleccion).' }
        foreach ($s in @($sel)) {
            $fila = $pend[[int]$s.Fila]
            if (-not $fila.WingetId) { $fila.WingetId = $s.Id; Write-Paso "  elegido: $($fila.Nombre) -> $($s.Id)" }
        }
    }
    $filas | Export-Csv -Path $CsvPath -NoTypeInformation -Encoding UTF8
    $quedan = @($pend | Where-Object { -not $_.WingetId }).Count
    Write-Paso "CSV actualizado. Siguen sin WingetId: $quedan (se instalan a mano; quedan en Pendientes_manuales.csv al correr -Fase Instalar)."
}

function Invoke-Instalar {
    param([string]$CsvPath)
    $carpeta = Split-Path $CsvPath -Parent
    $filas   = @(Import-Csv -Path $CsvPath -Encoding UTF8)
    $marcadas = @($filas | Where-Object { $_.Instalar -eq 'si' })
    if ($marcadas.Count -eq 0) { Write-Paso 'No hay filas con Instalar=si en el CSV.'; return }

    $auto = @($marcadas | Where-Object { $_.Origen -ne 'Portable' -and $_.WingetId })
    $porId = $auto | Group-Object WingetId | ForEach-Object { $_.Group | Select-Object -First 1 }
    $manual = @($marcadas | Where-Object { $_.Origen -eq 'Portable' -or -not $_.WingetId } | ForEach-Object {
        if ($_.Origen -eq 'Portable') { $m = 'Portable: se restaura copiando su carpeta, no se instala' }
        elseif ($_.Tipo -eq 'Plugin OBS') { $m = 'Plugin de OBS sin WingetId: reinstalar con su instalador (o copiar su carpeta de plugins)' }
        else { $m = 'Sin WingetId: buscar instalador a mano (o correr -Fase Resolver)' }
        [pscustomobject]@{ Nombre = $_.Nombre; Version = $_.Version; Tipo = $_.Tipo; Origen = $_.Origen; Ruta = $_.Ruta; Motivo = $m }
    })
    $manual | Export-Csv -Path (Join-Path $carpeta 'Pendientes_manuales.csv') -NoTypeInformation -Encoding UTF8

    Write-Paso "Plan: $(@($porId).Count) por winget, $($manual.Count) a mano (ver Pendientes_manuales.csv)."
    foreach ($x in $porId) { Write-Host ("   {0,-45} {1}" -f $x.Nombre, $x.WingetId) }
    if ($Simular) { Write-Paso 'Modo -Simular: no se instalo nada.'; return }
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        throw 'winget no esta disponible. Instala/actualiza "App Installer" desde la Microsoft Store y reintenta.'
    }
    if ((Read-Host "Instalar $(@($porId).Count) programas ahora? (s/n)") -notmatch '^[sSyY]') {
        Write-Paso 'Cancelado.'; return
    }

    $resultado = @()
    $n = 0
    foreach ($x in $porId) {
        $n++
        $id = $x.WingetId
        Write-Paso "[$n/$(@($porId).Count)] Instalando $($x.Nombre) ($id)..."
        $wargs = @('install', '--id', $id, '-e', '--silent', '--accept-package-agreements', '--accept-source-agreements')
        if ($id -match '^(9|X)[A-Z0-9]{11,13}$') { $wargs += @('--source', 'msstore') } else { $wargs += @('--source', 'winget') }
        & winget @wargs 2>&1 | Out-Null
        $cod = $LASTEXITCODE
        if ($cod -eq 0) { $r = 'OK' }
        elseif ($cod -eq -1978335135) { $r = 'Ya instalado' }
        else { $r = "FALLO (codigo $cod)" }
        Write-Paso "   -> $r"
        $resultado += [pscustomobject]@{ Nombre = $x.Nombre; WingetId = $id; Resultado = $r; Codigo = $cod }
    }
    $resultado | Export-Csv -Path (Join-Path $carpeta 'Resultado_instalacion.csv') -NoTypeInformation -Encoding UTF8
    $ok = @($resultado | Where-Object { $_.Resultado -in 'OK', 'Ya instalado' }).Count
    Write-Paso "Terminado: $ok correctos, $(@($resultado).Count - $ok) con fallo. Detalle en Resultado_instalacion.csv"
}

# ------------------------------------------------------------------ main
if (-not (Test-Admin)) {
    Write-Warning 'No estas como administrador. El inventario y las copias funcionan igual; para instalar programas conviene abrir PowerShell como administrador.'
}

function Get-CarpetaDelBackup {
    if ($CarpetaBackup) { return $CarpetaBackup }
    if ($Fase -eq 'Restaurar') { throw 'Indica la carpeta a restaurar con -CarpetaBackup <ruta>.' }
    return (Join-Path $Destino ('{0}_{1}_{2}' -f (Get-Date -Format 'yyyy-MM-dd_HHmmss'), $env:COMPUTERNAME))
}

function Start-Fase {
    param([string]$Nombre)
    $c = Get-CarpetaDelBackup
    New-Item -ItemType Directory -Path $c -Force | Out-Null
    $script:LogPath = Join-Path $c ('Log_' + $Nombre + '.txt')
    Write-Paso "Carpeta del backup: $c"
    return $c
}

switch ($Fase) {
    'Inventario' {
        $c = Start-Fase 'Inventario'
        $inv = Join-Path $c 'Inventario'
        New-Item -ItemType Directory -Path $inv -Force | Out-Null
        Invoke-Inventario -Carpeta $inv
    }
    'Usuario' {
        $c = Start-Fase 'Usuario'
        Invoke-Usuario -Carpeta $c
    }
    'Configs' {
        $c = Start-Fase 'Configs'
        Invoke-Configs -Carpeta $c
    }
    'Backup' {
        $c = Start-Fase 'Backup'
        $inv = Join-Path $c 'Inventario'
        New-Item -ItemType Directory -Path $inv -Force | Out-Null
        Invoke-Inventario -Carpeta $inv
        Invoke-Configs -Carpeta $c
        Invoke-Usuario -Carpeta $c
    }
    'Restaurar' {
        $c = Get-CarpetaDelBackup
        $script:LogPath = Join-Path $c 'Restaurar_log.txt'
        Write-Paso "Usando backup: $c"
        Invoke-Restaurar -Carpeta $c
    }
    'Resolver' {
        $csvPath = Get-CsvInventario
        $script:LogPath = Join-Path (Split-Path $csvPath -Parent) 'Resolver_log.txt'
        Write-Paso "Usando CSV: $csvPath"
        Invoke-Resolver -CsvPath $csvPath
    }
    'Instalar' {
        $csvPath = Get-CsvInventario
        $script:LogPath = Join-Path (Split-Path $csvPath -Parent) 'Instalacion_log.txt'
        Write-Paso "Usando CSV: $csvPath"
        Invoke-Instalar -CsvPath $csvPath
    }
}

Write-Paso 'Listo.'
