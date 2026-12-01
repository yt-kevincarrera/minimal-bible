# Compila La Biblia en APKs de RELEASE separados por arquitectura (ABI),
# mucho más livianos que el APK universal (~26-32 MB el de arm64 vs ~61 MB el
# universal, porque el universal mete las 3 arquitecturas dentro).
#
# Uso (PowerShell, desde la raíz del proyecto):
#   powershell -ExecutionPolicy Bypass -File tools/build_apk.ps1
#
# Requiere tener Flutter instalado y assets/data/rv1960.json ya presente
# (ver assets/data/README.md). Genera 3 APKs en
# build/app/outputs/flutter-apk/ :
#   *-arm64-v8a.apk    <- reparte ESTE (casi todos los teléfonos modernos)
#   *-armeabi-v7a.apk  <- teléfonos viejos de 32 bits
#   *-x86_64.apk       <- emuladores / equipos x86

param(
    [string]$BibleCatalogUrl,
    [string]$AppUpdatesUrl,
    [string]$BuildName,
    [int]$BuildNumber
)

$ErrorActionPreference = 'Stop'

if (-not ((Test-Path 'assets/data/rv1960.json') -and (Test-Path 'assets/data/edition.json'))) {
    throw 'Prepara Reina-Valera 1960 con --bundle reina-valera-1960 antes de compilar la distribución.'
}
$bundle = Get-Content -Raw -LiteralPath 'assets/data/edition.json' | ConvertFrom-Json
$bundleHash = (Get-FileHash -LiteralPath 'assets/data/rv1960.json' -Algorithm SHA256).Hash
if ($bundle.id -ne 'reina-valera-1960' -or $bundle.name -ne 'Reina-Valera 1960' -or $bundle.sha256 -ne $bundleHash) {
    throw 'El texto preinstalado de esta distribución debe ser Reina-Valera 1960 y coincidir con su huella.'
}

$flutterArgs = @('build', 'apk', '--release', '--split-per-abi')
if ($BibleCatalogUrl) { $flutterArgs += "--dart-define=BIBLE_CATALOG_URL=$BibleCatalogUrl" }
if ($AppUpdatesUrl) { $flutterArgs += "--dart-define=APP_UPDATES_URL=$AppUpdatesUrl" }
if ($BuildName) { $flutterArgs += "--build-name=$BuildName" }
if ($BuildNumber) { $flutterArgs += "--build-number=$BuildNumber" }
flutter @flutterArgs
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

$out = 'build/app/outputs/flutter-apk'
Write-Host ''
Write-Host "APKs generados en $out :" -ForegroundColor Green
Get-ChildItem $out -Filter *.apk | ForEach-Object {
    '{0,8:N1} MB  {1}' -f ($_.Length / 1MB), $_.Name
}
Write-Host ''
Write-Host 'Reparte el de arm64-v8a (salvo teléfonos muy viejos de 32 bits -> armeabi-v7a).'
