<#
.SYNOPSIS
    Selects an available lld-link for Windows builds. Cargo concurrency is set by .cargo/config.toml.
    Dot-sourced by `verify-windows.ps1` and `build-release-nsis.ps1`.
#>

function Initialize-CharkleCargoBuildEnv {
    # Prefer lld-link when installed and the shell has no explicit linker or RUSTFLAGS setting.
    if ([string]::IsNullOrWhiteSpace($env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER) -and
        [string]::IsNullOrWhiteSpace($env:RUSTFLAGS)) {
        $lldCandidate = $null
        $lldCmd = Get-Command lld-link -ErrorAction SilentlyContinue
        if ($lldCmd) {
            $lldCandidate = $lldCmd.Source
        } else {
            $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
            if (Test-Path $vswhere) {
                $vsInstall = & $vswhere -latest -products * -property installationPath 2>$null
                if ($vsInstall) {
                    $vsLld = Join-Path $vsInstall 'VC\Tools\Llvm\x64\bin\lld-link.exe'
                    if (Test-Path $vsLld) {
                        $lldCandidate = $vsLld
                    }
                }
            }
            if (-not $lldCandidate) {
                $llvmLld = Join-Path $env:ProgramFiles 'LLVM\bin\lld-link.exe'
                if (Test-Path $llvmLld) {
                    $lldCandidate = $llvmLld
                }
            }
        }

        if ($lldCandidate) {
            $env:CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_LINKER = $lldCandidate
            Write-Host "==> Using fast linker: $lldCandidate" -ForegroundColor DarkCyan
        }
    }
}
