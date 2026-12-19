<#
.SYNOPSIS
Compiles and loads the modular C# Mega Drive emulation engine (core\*.cs)
using .NET Framework 4.8 (C# 5.0) with automatic hash-based caching.
#>

function Import-PsmdCore {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [switch]$ForceRecompile
    )

    # Check if already loaded in current PowerShell session
    $existing = [AppDomain]::CurrentDomain.GetAssemblies() | Where-Object {
        $_.GetTypes() | Where-Object { $_.FullName -eq 'Psmd.Core.MegaDriveSystem' }
    }
    if ($existing -and -not $ForceRecompile) {
        return
    }

    $coreDir = Join-Path $RootDir 'core'
    $binDir  = Join-Path $RootDir 'bin'
    if (-not (Test-Path $binDir)) {
        New-Item -ItemType Directory -Path $binDir -Force | Out-Null
    }

    $csFiles = Get-ChildItem -Path $coreDir -Filter '*.cs' | Sort-Object Name
    if ($csFiles.Count -eq 0) {
        throw "No s'han trobat fitxers C# a '$coreDir'."
    }

    # Compute combined SHA256 hash of all C# modules
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $sb = New-Object System.Text.StringBuilder
    foreach ($f in $csFiles) {
        $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
        $h = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '')
        [void]$sb.AppendLine("$($f.Name):$h")
    }
    $combinedHash = [BitConverter]::ToString(
        $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($sb.ToString()))
    ).Replace('-', '')
    $sha.Dispose()

    $dllPath  = Join-Path $binDir 'Psmd.Core.dll'
    $hashPath = Join-Path $binDir 'core.sha256'

    $cacheValid = (-not $ForceRecompile) -and (Test-Path $dllPath) -and (Test-Path $hashPath) -and ((Get-Content $hashPath -Raw).Trim() -eq $combinedHash)

    if ($cacheValid) {
        try {
            [void][System.Reflection.Assembly]::LoadFrom($dllPath)
            return
        }
        catch {
            Write-Verbose "No s'ha pogut carregar la caché DLL, recompilant: $_"
        }
    }

    $paths = New-Object string[] $csFiles.Count
    for ($i = 0; $i -lt $csFiles.Count; $i++) {
        $paths[$i] = $csFiles[$i].FullName
    }

    $refs = @(
        'System.dll',
        'System.Core.dll',
        'System.Drawing.dll',
        'System.IO.Compression.dll',
        'System.IO.Compression.FileSystem.dll'
    )

    try {
        if (Test-Path $dllPath) { Remove-Item $dllPath -Force -ErrorAction Stop }
        Add-Type -Path $paths -ReferencedAssemblies $refs -OutputAssembly $dllPath -OutputType Library -ErrorAction Stop
        [System.IO.File]::WriteAllText($hashPath, $combinedHash, [System.Text.Encoding]::ASCII)
        [void][System.Reflection.Assembly]::LoadFrom($dllPath)
    }
    catch {
        # Fallback: compile directly into memory (e.g. if dllPath is locked by another process)
        Add-Type -Path $paths -ReferencedAssemblies $refs -ErrorAction Stop
    }
}
