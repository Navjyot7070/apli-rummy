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

# 2. Link resources and manifest (add assets cleanly with POSIX '/' via python below!)
& "$bt\aapt2.exe" link -o "$build\unaligned.apk" -I $platform `
  --manifest "$PSScriptRoot\app\src\main\AndroidManifest.xml" `
  --java "$build\gen" `
  --min-sdk-version 24 --target-sdk-version 36 `
  --version-code 2 --version-name "1.0.1" `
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

# 5. Package classes.dex AND assets/www/* with guaranteed POSIX forward slashes '/'
$pyScript = @"
import os, zipfile
apk_path = r'$build\unaligned.apk'
dex_path = r'$build\dex\classes.dex'
assets_root = r'$PSScriptRoot\app\src\main\assets'
with zipfile.ZipFile(apk_path, 'a', compression=zipfile.ZIP_DEFLATED) as zf:
    zf.write(dex_path, 'classes.dex')
    for dirpath, _, filenames in os.walk(assets_root):
        for fn in filenames:
            full = os.path.join(dirpath, fn)
            rel = os.path.relpath(full, assets_root).replace(os.sep, '/')
            arcname = 'assets/' + rel
            compress = zipfile.ZIP_STORED if fn.lower().endswith('.png') else zipfile.ZIP_DEFLATED
            zf.write(full, arcname, compress_type=compress)
"@
python -c $pyScript
if ($LASTEXITCODE -ne 0) { throw "python zip packaging failed" }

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

# Verify forward slashes & presence of assets/www/index.html
python -c "import zipfile; z=zipfile.ZipFile(r'$outApk'); names=z.namelist(); assert 'assets/www/index.html' in names, 'Missing assets/www/index.html'; bad=[n for n in names if '\\\\' in n]; assert not bad, f'Backslash entries found: {bad}'; print('APK entries verified:', len(names), 'files, zero backslashes')"
if ($LASTEXITCODE -ne 0) { throw "APK zip verification failed" }

Write-Host "APK BUILT SUCCESSFULLY: $outApk"
Get-Item $outApk | Select-Object Name, Length
