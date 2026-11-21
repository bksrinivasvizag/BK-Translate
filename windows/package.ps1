$ErrorActionPreference = 'Stop'

Push-Location -LiteralPath $PSScriptRoot
try {
    & ./build.ps1
    $exe = Get-Item -LiteralPath 'dist/bktranslation.exe'
    $version = $exe.VersionInfo.FileVersion
    if ($version -notmatch '^\d+\.\d+\.\d+\.\d+$') {
        throw "Unexpected BK Translate file version: $version"
    }

    $compiler = Get-Command ISCC.exe -ErrorAction SilentlyContinue
    if ($compiler) {
        $iscc = $compiler.Source
    } else {
        $iscc = Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'
    }
    if (-not (Test-Path -LiteralPath $iscc)) {
        throw 'Install Inno Setup 6 and add ISCC.exe to PATH, or use its default installation directory.'
    }

    & $iscc "/DAppVersion=$version" 'setup.iss'
    if ($LASTEXITCODE -ne 0) { throw 'Inno Setup compilation failed.' }

    Compress-Archive -LiteralPath 'dist/bktranslation.exe', 'dist/README.txt' `
        -DestinationPath 'dist/BK-Translate-Windows-Portable.zip' -Force
    Get-Item -LiteralPath 'dist/BK-Translate-Windows-Setup.exe', 'dist/BK-Translate-Windows-Portable.zip'
} finally {
    Pop-Location
}
