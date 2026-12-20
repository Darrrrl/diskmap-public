$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
function Invoke-DiskmapBuild {
    & dotnet @args
    if ($LASTEXITCODE -ne 0) { throw "dotnet failed ($LASTEXITCODE)" }
}
Invoke-DiskmapBuild run --project Tests -c Release
$stage = Join-Path $PSScriptRoot ("build/" + [Guid]::NewGuid().ToString("N"))
# Quoted, because PowerShell splits an unquoted -p:Name=Value into two arguments.
Invoke-DiskmapBuild publish Desktop -c Release -r win-x64 --self-contained true '-p:DebugType=None' -o $stage
Invoke-DiskmapBuild publish Mcp -c Release -r win-x64 --self-contained true '-p:DebugType=None' -o "$stage/helper"
Compress-Archive -Path "$stage/*" -DestinationPath "build/Diskmap-Windows-x64.zip" -Force
Write-Output "Open $stage/Diskmap.exe or extract build/Diskmap-Windows-x64.zip"
