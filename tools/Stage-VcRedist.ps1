# Stage a matched pair for the x64 host and x86 client/Ident worker.
# -Refresh checks Microsoft's stable channel. Offline builds can use the signed cache or VS.
param([Parameter(Mandatory)][string]$Destination, [string]$VsRoot, [switch]$Refresh)
$ErrorActionPreference = 'Stop'
function Get-RedistVersion([string]$File, [string]$Arch) {
    $signature = Get-AuthenticodeSignature -LiteralPath $File
    $info = (Get-Item -LiteralPath $File).VersionInfo
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '^CN=Microsoft Corporation,' -or
        $info.FileDescription -notlike "*Visual C++*($Arch)*") { throw "Invalid Microsoft $Arch redistributable at $File" }
    return [version]$info.FileVersion
}
$cache = Join-Path $PSScriptRoot 'vcredist'
$roots = @($cache, $Destination)
if ($VsRoot) {
    $roots += @(Get-ChildItem "$VsRoot/VC/Redist/MSVC" -Directory | Where-Object Name -Match '^\d+\.' | ForEach-Object FullName)
}
$temp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
try {
    if ($Refresh) {
        New-Item -ItemType Directory $temp | Out-Null
        foreach ($arch in 'x64','x86') {
            Invoke-WebRequest "https://aka.ms/vc14/vc_redist.$arch.exe" -OutFile "$temp/vc_redist.$arch.exe" -UseBasicParsing
        }
        $roots += $temp
    }
    $best = [version]'14.52.37025.0'
    foreach ($root in $roots) {
        if (!(Test-Path "$root/vc_redist.x64.exe") -or !(Test-Path "$root/vc_redist.x86.exe")) { continue }
        $version = Get-RedistVersion "$root/vc_redist.x64.exe" x64
        if ($version -ge $best -and $version -eq (Get-RedistVersion "$root/vc_redist.x86.exe" x86)) {
            $best = $version
            $source = $root
        }
    }
    if (!$source) { throw 'No signed VC++ runtime pair. Run Stage-VcRedist.ps1 with -Refresh.' }
    foreach ($folder in @($cache, $Destination) | Select-Object -Unique) {
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        foreach ($arch in 'x64','x86') {
            $file = "vc_redist.$arch.exe"
            if ((Test-Path "$folder/$file") -and (Get-RedistVersion "$folder/$file" $arch) -gt $best) {
                throw "Refusing to downgrade $folder/$file"
            }
            if ([IO.Path]::GetFullPath($source) -ne [IO.Path]::GetFullPath($folder)) {
                Copy-Item -LiteralPath "$source/$file" -Destination "$folder/$file" -Force
            }
            if ((Get-RedistVersion "$folder/$file" $arch) -ne $best) { throw "Version mismatch in $folder/$file" }
            Write-Host "$folder/$file $best $((Get-FileHash "$folder/$file").Hash)"
        }
    }
} finally {
    if (Test-Path -LiteralPath $temp) {
        foreach ($arch in 'x64','x86') { Remove-Item -LiteralPath "$temp/vc_redist.$arch.exe" -ErrorAction SilentlyContinue }
        Remove-Item -LiteralPath $temp
    }
}
