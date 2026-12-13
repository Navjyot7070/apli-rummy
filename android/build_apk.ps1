$ErrorActionPreference = "Stop"
$sdk = "$env:LOCALAPPDATA\Android\Sdk"
$bt = "$sdk\build-tools\36.0.0"
$platform = "$sdk\platforms\android-36\android.jar"
$jbr = "C:\Program Files\Android\Android Studio\jbr\bin"

$root = Split-Path -Parent $PSScriptRoot
$build = Join-Path $PSScriptRoot "build"
if (Test-Path $build) { Remove-Item -Recurse -Force $build }
New-Item -ItemType Directory -Force -Path "$build\gen", "$build\classes", "$build\dex" | Out-Null

# Sync latest web assets into android assets
$www = Join-Path $PSScriptRoot "app\src\main\assets\www"
New-Item -ItemType Directory -Force -Path $www | Out-Null
Copy-Item "$root\index.html", "$root\manifest.json", "$root\pwa.js", "$root\sw.js", "$root\logo.png", "$root\icon-192.png", "$root\icon-512.png" -Destination $www -Force

# 1. Compile Android resources
& "$bt\aapt2.exe" compile --dir "$PSScriptRoot\app\src\main\res" -o "$build\res.zip"
if ($LASTEXITCODE -ne 0) { throw "aapt2 compile failed" }

# 2. Link resources, manifest, and assets
& "$bt\aapt2.exe" link -o "$build\unaligned.apk" -I $platform `
  --manifest "$PSScriptRoot\app\src\main\AndroidManifest.xml" `
  -A "$PSScriptRoot\app\src\main\assets" `
  --java "$build\gen" `
  --min-sdk-version 24 --target-sdk-version 36 `
  --version-code 1 --version-name "1.0.0" `
  "$build\res.zip"
if ($LASTEXITCODE -ne 0) { throw "aapt2 link failed" }

# 3. Compile Java sources (targeting Java 17 bytecode for Android D8)
$javaFiles = @(
  "$build\gen\com\aplirummy\app\R.java",
  "$PSScriptRoot\app\src\main\java\com\aplirummy\app\MainActivity.java"
)
& "$jbr\javac.exe" --release 17 -cp $platform -d "$build\classes" $javaFiles
if ($LASTEXITCODE -ne 0) { throw "javac failed" }

# 4. Dex bytecode with D8
$classFiles = Get-ChildItem "$build\classes" -Recurse -Filter "*.class" | Select-Object -ExpandProperty FullName
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
& "$bt\d8.bat" --release --min-api 24 --lib $platform --output "$build\dex" $classFiles
if ($LASTEXITCODE -ne 0) { throw "d8 failed" }

# 5. Package classes.dex into APK
& "$jbr\jar.exe" uf "$build\unaligned.apk" -C "$build\dex" classes.dex
if ($LASTEXITCODE -ne 0) { throw "jar uf failed" }

# 6. Zipalign
& "$bt\zipalign.exe" -f -p 4 "$build\unaligned.apk" "$build\aligned.apk"
if ($LASTEXITCODE -ne 0) { throw "zipalign failed" }

# 7. Sign Release APK
$outApk = Join-Path $root "apli-rummy.apk"
& "$bt\apksigner.bat" sign --ks "$PSScriptRoot\app\release.keystore" `
  --ks-pass pass:aplirummy --key-pass pass:aplirummy --ks-key-alias aplirummy `
  --out $outApk "$build\aligned.apk"
if ($LASTEXITCODE -ne 0) { throw "apksigner sign failed" }

& "$bt\apksigner.bat" verify --verbose $outApk
if ($LASTEXITCODE -ne 0) { throw "apksigner verify failed" }

Write-Host "APK BUILT SUCCESSFULLY: $outApk"
Get-Item $outApk | Select-Object Name, Length
