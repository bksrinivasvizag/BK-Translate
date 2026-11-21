# Builds dist\bktranslation.exe (single file, runs on Windows 10/11 with the built-in .NET Framework 4.8).
# Needs: the .NET SDK (for the C# compiler) and lib\Concentus.dll (Concentus 1.1.7 from nuget.org).
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $here

$fw = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319"
$facade = Get-ChildItem "$env:WINDIR\Microsoft.NET\assembly\GAC_MSIL\System.Runtime" -Recurse -Filter System.Runtime.dll |
          Select-Object -First 1
$sdkVersion = & dotnet --version
if ($LASTEXITCODE -ne 0) { throw "Install the .NET SDK." }
$sdkPattern = '^' + [regex]::Escape($sdkVersion.Trim()) + ' \[(?<path>.+)\]$'
$csc = $null
foreach ($sdk in (& dotnet --list-sdks)) {
    if ($sdk -match $sdkPattern) {
        $csc = Join-Path $Matches.path "$sdkVersion\Roslyn\bincore\csc.dll"
        break
    }
}
if (-not $csc -or -not (Test-Path -LiteralPath $csc)) {
    throw "C# compiler not found for .NET SDK $sdkVersion."
}
if (-not $facade) { throw "System.Runtime facade not found (.NET Framework 4.5+ required)." }
if (-not (Test-Path "lib\Concentus.dll")) { throw "lib\Concentus.dll is missing." }

# App icon: blue rounded square with a white microphone (PNG images inside an .ico file).
if (-not (Test-Path "app.ico")) {
    Add-Type -AssemblyName System.Drawing
    $sizes = 16, 24, 32, 48, 64, 256
    $pngs = foreach ($size in $sizes) {
        $bmp = New-Object System.Drawing.Bitmap $size, $size
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.Clear([System.Drawing.Color]::Transparent)
        $k = $size / 256.0
        $p = New-Object System.Drawing.Drawing2D.GraphicsPath
        $r = 60 * $k; $o = 8 * $k; $w = 240 * $k
        $p.AddArc($o, $o, $r, $r, 180, 90); $p.AddArc($o + $w - $r, $o, $r, $r, 270, 90)
        $p.AddArc($o + $w - $r, $o + $w - $r, $r, $r, 0, 90); $p.AddArc($o, $o + $w - $r, $r, $r, 90, 90)
        $p.CloseFigure()
        $g.FillPath((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(31, 111, 235))), $p)
        $white = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::White)
        $cap = New-Object System.Drawing.Drawing2D.GraphicsPath
        $cx = 100 * $k; $cy = 44 * $k; $cw = 56 * $k; $ch = 108 * $k
        $cap.AddArc($cx, $cy, $cw, $cw, 180, 180); $cap.AddArc($cx, $cy + $ch - $cw, $cw, $cw, 0, 180); $cap.CloseFigure()
        $g.FillPath($white, $cap)
        $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::White), ([Math]::Max(1.5, 14 * $k))
        $pen.StartCap = 'Round'; $pen.EndCap = 'Round'
        $g.DrawArc($pen, 72 * $k, 70 * $k, 112 * $k, 112 * $k, 0, 180)
        $g.DrawLine($pen, 128 * $k, 182 * $k, 128 * $k, 208 * $k)
        $g.DrawLine($pen, 96 * $k, 210 * $k, 160 * $k, 210 * $k)
        $ms = New-Object System.IO.MemoryStream
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        $g.Dispose(); $bmp.Dispose()
        , $ms.ToArray()
    }
    $out = New-Object System.IO.MemoryStream
    $bw = New-Object System.IO.BinaryWriter $out
    $bw.Write([UInt16]0); $bw.Write([UInt16]1); $bw.Write([UInt16]$sizes.Count)
    $offset = 6 + 16 * $sizes.Count
    for ($i = 0; $i -lt $sizes.Count; $i++) {
        $s = $sizes[$i]; $d = $pngs[$i]
        $bw.Write([byte]($(if ($s -ge 256) { 0 } else { $s }))); $bw.Write([byte]($(if ($s -ge 256) { 0 } else { $s })))
        $bw.Write([byte]0); $bw.Write([byte]0); $bw.Write([UInt16]1); $bw.Write([UInt16]32)
        $bw.Write([UInt32]$d.Length); $bw.Write([UInt32]$offset)
        $offset += $d.Length
    }
    foreach ($d in $pngs) { $bw.Write($d) }
    $bw.Flush()
    [System.IO.File]::WriteAllBytes((Join-Path $here "app.ico"), $out.ToArray())
}

New-Item -ItemType Directory -Force dist | Out-Null
$sources = Get-ChildItem src\*.cs | ForEach-Object { $_.FullName }
$cscArgs = @(
    '/nologo', '/noconfig', '/nostdlib+', '/target:winexe', '/platform:anycpu', '/optimize+',
    '/langversion:latest', '/warn:4', '/nowarn:1701,1702',
    '/out:dist\bktranslation.exe', '/win32manifest:app.manifest', '/win32icon:app.ico',
    '/resource:lib\Concentus.dll,Concentus.dll',
    "/r:$fw\mscorlib.dll", "/r:$fw\System.dll", "/r:$fw\System.Core.dll",
    "/r:$fw\System.Drawing.dll", "/r:$fw\System.Windows.Forms.dll",
    "/r:$($facade.FullName)", '/r:lib\Concentus.dll'
) + $sources
& dotnet $csc @cscArgs
if ($LASTEXITCODE -ne 0) { throw "Build failed." }
Get-Item dist\bktranslation.exe | Select-Object Name, Length, LastWriteTime
