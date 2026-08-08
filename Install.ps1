<#
.SYNOPSIS
    Installs the JNLP launcher and makes it the handler for .jnlp files.

.DESCRIPTION
    Copies src\ to the install directory and repoints one registry value:

        HKCU\Software\Classes\JNLPFile\shell\open\command

    Everything lives under HKCU, so no administrator rights are needed and no
    other user on the machine is affected. java.security is not modified, the
    Java Control Panel is not touched, and javaws stays installed and working.

    The previous handler is recorded so Uninstall.ps1 can put it back exactly.

.PARAMETER InstallDir
    Where to copy the launcher. Default: %LOCALAPPDATA%\JNLP-Launcher

.PARAMETER NoAssociate
    Copy the files but leave the .jnlp association alone.

.EXAMPLE
    .\Install.ps1
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'JNLP-Launcher'),
    [switch]$NoAssociate
)

$ErrorActionPreference = 'Stop'

$src = Join-Path $PSScriptRoot 'src'
if (-not (Test-Path $src)) { throw "src\ not found next to Install.ps1 ($PSScriptRoot)" }

# --- copy -------------------------------------------------------------------
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
Copy-Item -Path (Join-Path $src '*') -Destination $InstallDir -Recurse -Force
Copy-Item -Path (Join-Path $PSScriptRoot 'README.md') -Destination $InstallDir -Force -ErrorAction SilentlyContinue
Write-Host "Installed to $InstallDir" -ForegroundColor Green

if ($NoAssociate) {
    Write-Host 'Association left unchanged (-NoAssociate).'
    Write-Host "Run it manually: $InstallDir\Launch-JNLP.ps1 <file.jnlp>"
    return
}

# --- remember what was there before -----------------------------------------
$openKey = 'HKCU:\Software\Classes\JNLPFile\shell\open\command'
$previous = (Get-ItemProperty -Path $openKey -Name '(default)' -ErrorAction SilentlyContinue).'(default)'
if (-not $previous) {
    $previous = (Get-ItemProperty -Path 'Registry::HKEY_CLASSES_ROOT\JNLPFile\shell\open\command' `
                                  -Name '(default)' -ErrorAction SilentlyContinue).'(default)'
}

$state = 'HKCU:\Software\JNLP-Launcher'
New-Item -Path $state -Force | Out-Null
if ($previous) { Set-ItemProperty -Path $state -Name 'PreviousOpenCommand' -Value $previous }
Set-ItemProperty -Path $state -Name 'InstallDir' -Value $InstallDir

# --- associate ---------------------------------------------------------------
$wscript = Join-Path $env:SystemRoot 'System32\wscript.exe'
$command = '"{0}" "{1}" "%1"' -f $wscript, (Join-Path $InstallDir 'Launch-JNLP.vbs')

New-Item -Path $openKey -Force | Out-Null
Set-ItemProperty -Path $openKey -Name '(default)' -Value $command

New-Item -Path 'HKCU:\Software\Classes\.jnlp' -Force | Out-Null
Set-ItemProperty -Path 'HKCU:\Software\Classes\.jnlp' -Name '(default)' -Value 'JNLPFile'

# --- right-click escape hatch, if javaws still exists ------------------------
$javaws = @(
    $env:JAVA_HOME
    Get-ChildItem "$env:ProgramFiles\Java" -Directory -ErrorAction SilentlyContinue | ForEach-Object FullName
    Get-ChildItem "${env:ProgramFiles(x86)}\Java" -Directory -ErrorAction SilentlyContinue | ForEach-Object FullName
) | Where-Object { $_ } | ForEach-Object { Join-Path $_ 'bin\javaws.exe' } |
    Where-Object { Test-Path $_ } | Select-Object -First 1

if ($javaws) {
    $verb = 'HKCU:\Software\Classes\JNLPFile\shell\openwithjavaws'
    New-Item -Path "$verb\command" -Force | Out-Null
    Set-ItemProperty -Path $verb           -Name '(default)' -Value 'Open with Java Web Start'
    Set-ItemProperty -Path "$verb\command" -Name '(default)' -Value ('"{0}" "%1"' -f $javaws)
}

# --- tell Explorer associations changed (SHCNE_ASSOCCHANGED) -----------------
Add-Type -Namespace Win32 -Name Shell -MemberDefinition @'
[DllImport("shell32.dll")]
public static extern void SHChangeNotify(int eventId, uint flags, IntPtr item1, IntPtr item2);
'@
[Win32.Shell]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero)

Write-Host ''
Write-Host '.jnlp files now open with this launcher.' -ForegroundColor Green
Write-Host "  before : $previous"
Write-Host "  after  : $command"
Write-Host ''
Write-Host 'Verify with:' -ForegroundColor Cyan
Write-Host "  `$env:JNLP_DRYRUN=1; & '$InstallDir\Launch-JNLP.ps1' <file.jnlp> -DryRun"
Write-Host 'Undo with:' -ForegroundColor Cyan
Write-Host "  .\Uninstall.ps1"
