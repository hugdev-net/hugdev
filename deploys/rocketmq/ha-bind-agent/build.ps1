$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    & mvn.cmd -B clean package @args
    if ($LASTEXITCODE -ne 0) { throw "Maven failed: $LASTEXITCODE" }
    Write-Host "Agent JAR: $PSScriptRoot/target/ha-bind-agent-1.0.0.jar"
} finally { Pop-Location }
