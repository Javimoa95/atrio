# Builds dist\ATRIO-win32-x64\ATRIO.exe from the Electron runtime + this folder's app files.
# (Same result as electron-packager, which can't unzip on Node 26.)
$ErrorActionPreference = "Stop"
$app = $PSScriptRoot
$out = Join-Path $app "dist\ATRIO-win32-x64"
Get-Process ATRIO -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Milliseconds 500
if (Test-Path $out) { Remove-Item $out -Recurse -Force }
Copy-Item (Join-Path $app "node_modules\electron\dist") $out -Recurse
Rename-Item (Join-Path $out "electron.exe") "ATRIO.exe"
Remove-Item (Join-Path $out "resources\default_app.asar") -ErrorAction SilentlyContinue
$res = Join-Path $out "resources\app"
New-Item -ItemType Directory $res | Out-Null
foreach ($f in "package.json", "main.js", "preload.js", "icon.ico", "icon.png", "tray.png") { Copy-Item (Join-Path $app $f) $res }
& (Join-Path $app "node_modules\rcedit\bin\rcedit-x64.exe") (Join-Path $out "ATRIO.exe") `
  --set-icon (Join-Path $app "icon.ico") `
  --set-version-string ProductName ATRIO --set-version-string FileDescription ATRIO `
  --set-version-string CompanyName "Origen Labs" --set-version-string OriginalFilename ATRIO.exe `
  --set-version-string InternalName ATRIO --set-file-version 1.0.0 --set-product-version 1.0.0
if ($LASTEXITCODE) { throw "rcedit failed" }
"built: $(Join-Path $out 'ATRIO.exe')"
