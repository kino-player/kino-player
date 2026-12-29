param(
  [string]$Version = ""
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$AppRoot = Split-Path -Parent $ScriptDir

if (-not $Version) {
  $line = Select-String -Path (Join-Path $AppRoot "shard.yml") -Pattern '^version:\s*(.+)$' | Select-Object -First 1
  $Version = $line.Matches[0].Groups[1].Value.Trim()
}
$Version = $Version.TrimStart("v")

$OutDir = if ($env:OUT_DIR) { $env:OUT_DIR } else { Join-Path $AppRoot "dist" }
$PkgName = "Kino-Player-$Version-windows-x86_64"
$StageDir = Join-Path $OutDir $PkgName

Write-Host "==> Packaging Kino Player v$Version (Windows x86_64)"

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
if (Test-Path $StageDir) { Remove-Item -Recurse -Force $StageDir }
New-Item -ItemType Directory -Force -Path $StageDir | Out-Null

# 1. Build release executable
Push-Location $AppRoot
try {
  $ExePath = Join-Path $StageDir "kino-player.exe"
  crystal build --release -Dexecution_context -o $ExePath main.cr
  if ($LASTEXITCODE -ne 0) { throw "crystal build failed with exit code $LASTEXITCODE" }
} finally {
  Pop-Location
}

# 2. Bundle any runtime DLLs placed next to libs or in vcpkg/crystal paths if present
$DllSearchDirs = @(
  (Join-Path $AppRoot "lib"),
  $env:VCPKG_INSTALLED_BIN
) | Where-Object { $_ -and (Test-Path $_) }

foreach ($dir in $DllSearchDirs) {
  Get-ChildItem -Path $dir -Filter "*.dll" -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
    $dest = Join-Path $StageDir $_.Name
    if (-not (Test-Path $dest)) {
      Copy-Item $_.FullName $dest
    }
  }
}

Copy-Item (Join-Path $AppRoot "LICENSE") (Join-Path $StageDir "LICENSE")
Copy-Item (Join-Path $AppRoot "README.md") (Join-Path $StageDir "README.md")

# 3. Zip + sha256
$ZipPath = Join-Path $OutDir "$PkgName.zip"
if (Test-Path $ZipPath) { Remove-Item -Force $ZipPath }
Compress-Archive -Path $StageDir -DestinationPath $ZipPath

$Hash = (Get-FileHash -Path $ZipPath -Algorithm SHA256).Hash.ToLower()
"$Hash  $PkgName.zip" | Out-File -FilePath "$ZipPath.sha256" -Encoding ascii -NoNewline

Remove-Item -Recurse -Force $StageDir
Write-Host "==> Done! $ZipPath"
