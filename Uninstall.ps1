<#
.SYNOPSIS
    Restores the original .jnlp association and optionally deletes the launcher.

.PARAMETER RemoveFiles
    Also delete the install directory, including the cached JARs and logs.

.EXAMPLE
    .\Uninstall.ps1
    .\Uninstall.ps1 -RemoveFiles
#>
[CmdletBinding()]
param([switch]$RemoveFiles)

$ErrorActionPreference = 'Stop'

$state      = 'HKCU:\Software\JNLP-Launcher'
$openKey    = 'HKCU:\Software\Classes\JNLPFile\shell\open\command'
$previous   = (Get-ItemProperty -Path $state -Name 'PreviousOpenCommand' -ErrorAction SilentlyContinue).PreviousOpenCommand
$installDir = (Get-ItemProperty -Path $state -Name 'InstallDir'          -ErrorAction SilentlyContinue).InstallDir

if ($previous) {
    New-Item -Path $openKey -Force | Out-Null
    Set-ItemProperty -Path $openKey -Name '(default)' -Value $previous
    Write-Host "Restored: $previous" -ForegroundColor Green
} else {
    # Nothing recorded: drop the per-user override so the machine-wide default applies again.
    if (Test-Path 'HKCU:\Software\Classes\JNLPFile') {
        Remove-Item 'HKCU:\Software\Classes\JNLPFile' -Recurse -Force
    }
    Write-Host 'Removed the per-user override; the system default handler applies again.' -ForegroundColor Green
}

foreach ($verb in 'HKCU:\Software\Classes\JNLPFile\shell\openwithjavaws',
                  'HKCU:\Software\Classes\JNLPFile\shell\kvmlauncher') {
    if (Test-Path $verb) { Remove-Item $verb -Recurse -Force }
}

Add-Type -Namespace Win32 -Name ShellU -MemberDefinition @'
[DllImport("shell32.dll")]
public static extern void SHChangeNotify(int eventId, uint flags, IntPtr item1, IntPtr item2);
'@
[Win32.ShellU]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero)

if ($RemoveFiles -and $installDir -and (Test-Path $installDir)) {
    Remove-Item $installDir -Recurse -Force
    Write-Host "Deleted $installDir" -ForegroundColor Green
} elseif ($installDir) {
    Write-Host "Files kept in $installDir (use -RemoveFiles to delete them)."
}

if (Test-Path $state) { Remove-Item $state -Recurse -Force }
