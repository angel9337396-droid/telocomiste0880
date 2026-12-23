$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$server = Join-Path $root 'bin\TabletServer.exe'

if (-not (Test-Path -LiteralPath $server -PathType Leaf)) {
    throw 'No se encontró el servidor. Compílalo siguiendo el README de AndroidWeb.'
}

$listeners = @(Get-NetTCPConnection -LocalPort 8765 -State Listen -ErrorAction SilentlyContinue)
if ($listeners.Count -gt 0) {
    throw 'El puerto 8765 ya está en uso. No se inició otro servidor.'
}

if ([string]::IsNullOrWhiteSpace($env:RESTAURANT_DB_CONNECTION)) {
    $env:RESTAURANT_DB_CONNECTION = 'Data Source=ANGELPC\SQLEXPRESS;Initial Catalog=restaurant;Integrated Security=True;TrustServerCertificate=True;Connect Timeout=5'
}

$connection = New-Object System.Data.SqlClient.SqlConnection $env:RESTAURANT_DB_CONNECTION
try {
    $connection.Open()
}
catch {
    throw "No se pudo conectar a la base de datos de la PC: $($_.Exception.Message)"
}
finally {
    $connection.Dispose()
}

$passwordPorDefecto = 'admin123'
if ([string]::IsNullOrEmpty($env:RESTAURANT_TABLET_TOKEN)) { $env:RESTAURANT_TABLET_TOKEN = $passwordPorDefecto }
if ([string]::IsNullOrEmpty($env:RESTAURANT_TABLET_ADMIN_PASSWORD)) { $env:RESTAURANT_TABLET_ADMIN_PASSWORD = $passwordPorDefecto }
$env:RESTAURANT_TABLET_FILES = $root

Write-Host 'Base de datos conectada. Deja esta terminal abierta.'
Write-Host 'Clave de la tablet y contraseña de administración (por defecto): admin123'
Write-Host 'Para usar otra, define RESTAURANT_TABLET_TOKEN y RESTAURANT_TABLET_ADMIN_PASSWORD antes de iniciar (mínimo 8 caracteres).'
Write-Host 'Cuando aparezca "Servidor local iniciado", abre http://localhost:8765/MainSystem.html'
Write-Host 'Para detener el servidor, pulsa Ctrl+C.'
& $server
if ($LASTEXITCODE -ne 0) {
    throw "El servidor terminó con código $LASTEXITCODE. Revisa el error anterior."
}
