<#
.SYNOPSIS
    Launches Java Web Start (.jnlp) applications without javaws.

.DESCRIPTION
    Avocent/Dell KVM appliances (DSR/DSView switches, iDRAC virtual console,
    Supermicro and other BMCs) ship viewer JARs signed with SHA1withRSA.
    Current Java 8 builds list SHA1 in `jdk.jar.disabledAlgorithms`, so javaws
    treats those JARs as unsigned. Because the JNLP requests <all-permissions/>,
    the launch dies with:

        JNLPException[category: Security Error : Exception: null : LaunchDesc: ...]
            at com.sun.javaws.security.JNLPSignedResourcesHelper.checkSignedResources

    This script skips Web Start entirely: it reads the JNLP, fetches the JARs,
    unpacks the native libraries and invokes the application's main-class through
    java.exe directly. Plain `java -cp` never verifies JAR signatures, so the
    problem cannot occur. No changes to java.security, no admin rights.

.PARAMETER JnlpPath
    The .jnlp file to run. Defaults to the newest .jnlp in your Downloads folder.

.PARAMETER JavaHome
    Force a specific JRE/JDK. By default the newest usable Java 8 or 7 is picked.

.PARAMETER Console
    Run java.exe attached to the current console so you can read the output.

.PARAMETER DryRun
    Download, unpack and print the command line, but do not start the viewer.

.PARAMETER LegacyTls
    Re-enable TLSv1/TLSv1.1 for this launch only, via a per-process
    java.security override. Needed by old BMC firmware that cannot do TLS 1.2.
    Nothing is written to the JRE's own configuration.

.PARAMETER ListJava
    Print every Java runtime found, with its bitness, and exit.

.EXAMPLE
    .\Launch-JNLP.ps1 viewer.jnlp

.EXAMPLE
    .\Launch-JNLP.ps1 viewer.jnlp -Console -LegacyTls

.LINK
    https://github.com/nicolaspastorello/kvm-jnlp-launcher
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$JnlpPath,

    [string]$JavaHome,

    [switch]$Console,
    [switch]$DryRun,
    [switch]$LegacyTls,
    [switch]$ListJava
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

# Lets the file-association chain (wscript -> powershell) be tested without
# actually opening a viewer window.
if ($env:JNLP_DRYRUN   -eq '1') { $DryRun    = $true }
if ($env:JNLP_LEGACYTLS -eq '1') { $LegacyTls = $true }

$root    = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$logDir  = Join-Path $root 'logs'
$logFile = Join-Path $logDir 'launch.log'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

#region helpers ---------------------------------------------------------------

function Write-Log {
    param([string]$Message, [string]$Color = 'DarkGray')
    Add-Content -LiteralPath $logFile -Encoding UTF8 -Value (
        '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message)
    if ($Console -or $DryRun -or $ListJava) { Write-Host $Message -ForegroundColor $Color }
}

function Show-Error {
    param([string]$Message)
    Write-Log "ERROR: $Message" 'Red'
    if ($Console -or $DryRun -or $ListJava) { return }
    # Association launches are windowless, so failures need a dialog or they vanish.
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.MessageBox]::Show(
            "$Message`n`nLog: $logFile", 'JNLP Launcher',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    } catch { }
}

# Quote a single argument the way CommandLineToArgvW expects. Required because
# JNLP arguments legitimately contain literal double quotes, e.g.
#   path=a:10.0.0.10,r:XXXXXX-XXXXXX,c:0,e:1,s:"SRV-01",l:120
# Getting this wrong silently splits the argument and the viewer fails to connect.
function ConvertTo-CmdArg {
    param([string]$Value)
    if ($Value -eq '')            { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append('"')
    $slashes = 0
    foreach ($ch in $Value.ToCharArray()) {
        switch ($ch) {
            '\' { $slashes++ }
            '"' { [void]$sb.Append('\' * ($slashes * 2 + 1)); [void]$sb.Append('"'); $slashes = 0 }
            default {
                if ($slashes) { [void]$sb.Append('\' * $slashes); $slashes = 0 }
                [void]$sb.Append($ch)
            }
        }
    }
    [void]$sb.Append('\' * ($slashes * 2))
    [void]$sb.Append('"')
    return $sb.ToString()
}

# Read the PE header to tell x64 from x86. The JVM's bitness - not the OS's -
# decides which nativelib block applies; a 32-bit JRE cannot load Win64 DLLs.
function Get-ExeBitness {
    param([string]$Path)
    try {
        $fs = [IO.File]::OpenRead($Path)
        try {
            $br = [IO.BinaryReader]::new($fs)
            $fs.Position = 0x3C
            $peOffset = $br.ReadInt32()
            $fs.Position = $peOffset
            if ($br.ReadUInt32() -ne 0x00004550) { return 'unknown' }   # 'PE\0\0'
            switch ($br.ReadUInt16()) {
                0x8664  { 'x64' }
                0x014c  { 'x86' }
                default { 'unknown' }
            }
        } finally { $fs.Dispose() }
    } catch { 'unknown' }
}

function Get-JavaRuntimes {
    $paths = [System.Collections.Generic.List[string]]::new()

    if ($env:JAVA_HOME) { $paths.Add($env:JAVA_HOME) }

    # Oracle registers under JavaSoft; the OpenJDK distributions each use their own vendor key.
    $vendors = 'JavaSoft', 'Eclipse Adoptium', 'Eclipse Foundation', 'AdoptOpenJDK',
               'Azul Systems', 'Amazon Corretto', 'Microsoft', 'BellSoft', 'Semeru'
    foreach ($hive in 'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node') {
        foreach ($vendor in $vendors) {
            $vkey = Join-Path $hive $vendor
            if (-not (Test-Path $vkey)) { continue }
            # <vendor>\<product>\<version>\JavaHome, depth varies between distributions
            foreach ($sub in Get-ChildItem $vkey -Recurse -Depth 2 -ErrorAction SilentlyContinue) {
                $h = (Get-ItemProperty $sub.PSPath -Name 'JavaHome' -ErrorAction SilentlyContinue).JavaHome
                if ($h) { $paths.Add($h) }
            }
        }
    }

    $bases = foreach ($pf in $env:ProgramFiles, ${env:ProgramFiles(x86)}) {
        if (-not $pf) { continue }
        'Java', 'Eclipse Adoptium', 'Eclipse Foundation', 'AdoptOpenJDK', 'Zulu',
        'Amazon Corretto', 'Microsoft', 'BellSoft', 'RedHat', 'Semeru' |
            ForEach-Object { Join-Path $pf $_ }
    }
    foreach ($base in $bases) {
        if (Test-Path $base) {
            Get-ChildItem $base -Directory -ErrorAction SilentlyContinue |
                ForEach-Object { $paths.Add($_.FullName) }
        }
    }

    $seen = @{}
    foreach ($p in $paths) {
        if (-not $p) { continue }
        $p = $p.TrimEnd('\')
        if ($seen.ContainsKey($p.ToLower())) { continue }
        $seen[$p.ToLower()] = $true

        $javaw = Join-Path $p 'bin\javaw.exe'
        if (-not (Test-Path $javaw)) { continue }

        # Prefer the JVM's own `release` file (present since Java 8) over the
        # directory name, which varies wildly between distributions.
        $ver     = 0
        $relFile = Join-Path $p 'release'
        if (Test-Path $relFile) {
            $line = Select-String -LiteralPath $relFile -Pattern '^JAVA_VERSION="?([^"]+)"?' -ErrorAction SilentlyContinue |
                    Select-Object -First 1
            if ($line) {
                $v = $line.Matches[0].Groups[1].Value           # 1.8.0_432  |  21.0.10
                if ($v -match '^1\.(\d+)')  { $ver = [int]$Matches[1] }
                elseif ($v -match '^(\d+)') { $ver = [int]$Matches[1] }
            }
        }
        if ($ver -eq 0) {
            # Java 7 and older have no release file. The legacy pattern must not be
            # preceded by a digit, or the "1.0." inside "jdk-21.0.10" matches as 0.
            $leaf = Split-Path $p -Leaf
            if     ($leaf -match '(?:^|[^\d])1\.(\d)\.')                            { $ver = [int]$Matches[1] }
            elseif ($leaf -match '(?:^|[^\d])(?:jdk|jre|zulu|temurin|corretto|semeru|openjdk)-?(\d+)') { $ver = [int]$Matches[1] }
        }

        [pscustomobject]@{
            Path    = $p
            Version = $ver
            Bitness = Get-ExeBitness $javaw
        }
    }
}

function Get-RemoteFile {
    param([string]$Url, [string]$OutFile)

    # BMC and KVM web servers use self-signed certificates and often only old TLS.
    try {
        [Net.ServicePointManager]::SecurityProtocol =
            [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11 -bor [Net.SecurityProtocolType]::Tls
    } catch {
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
    }
    [Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }

    $tmp = "$OutFile.part"
    try {
        $wc = New-Object System.Net.WebClient
        try { $wc.DownloadFile($Url, $tmp) } finally { $wc.Dispose() }
    } catch {
        # .NET Core can refuse legacy TLS outright; Windows' curl.exe usually copes.
        Write-Log "WebClient failed ($($_.Exception.Message)); retrying with curl.exe"
        $curl = Join-Path $env:SystemRoot 'System32\curl.exe'
        if (-not (Test-Path $curl)) { throw }
        & $curl -k -sS -f -o $tmp $Url
        if ($LASTEXITCODE -ne 0) { throw "curl.exe exited $LASTEXITCODE for $Url" }
    }
    Move-Item -LiteralPath $tmp -Destination $OutFile -Force
}

function Invoke-JavawsFallback {
    param([string]$Path, [string]$Reason)
    Write-Log "unsupported JNLP feature ($Reason); handing over to javaws" 'Yellow'
    $ws = Get-JavaRuntimes |
          Sort-Object @{e = { $_.Version -eq 7 }; Descending = $true}, Version |
          ForEach-Object { Join-Path $_.Path 'bin\javaws.exe' } |
          Where-Object { Test-Path $_ } |
          Select-Object -First 1
    if (-not $ws) { throw "This JNLP needs javaws ($Reason) but no javaws.exe was found." }
    Start-Process -FilePath $ws -ArgumentList (ConvertTo-CmdArg $Path)
}

#endregion --------------------------------------------------------------------

try {
    if ($ListJava) {
        Get-JavaRuntimes | Sort-Object Version -Descending |
            Format-Table @{n='Java';e={$_.Version}}, Bitness, Path -AutoSize | Out-String | Write-Host
        return
    }

    Write-Log ('=' * 70)

    # -- 1. locate the JNLP ----------------------------------------------------
    if (-not $JnlpPath) {
        $JnlpPath = Get-ChildItem "$env:USERPROFILE\Downloads" -Filter '*.jnlp' -File -ErrorAction SilentlyContinue |
                    Sort-Object LastWriteTime -Descending |
                    Select-Object -First 1 -ExpandProperty FullName
        if (-not $JnlpPath) { throw "No .jnlp file found in $env:USERPROFILE\Downloads" }
    }
    $JnlpPath = (Resolve-Path -LiteralPath $JnlpPath).Path
    Write-Log "jnlp: $JnlpPath"

    [xml]$jnlp = Get-Content -LiteralPath $JnlpPath -Raw

    # -- 2. can we handle this JNLP? -------------------------------------------
    # XPath, not member access: $jnlp.jnlp.resources is an array, and
    # $array.extension returns an array of nulls, which is truthy in PowerShell.
    function Test-Node { param([string]$Name) @($jnlp.SelectNodes("//*[local-name()='$Name']")).Count -gt 0 }

    if (Test-Node 'applet-desc') { Invoke-JavawsFallback $JnlpPath 'applet-desc'; return }
    if (Test-Node 'extension')   { Invoke-JavawsFallback $JnlpPath '<extension>';  return }

    $mainClass = [string]$jnlp.jnlp.'application-desc'.'main-class'
    if (-not $mainClass)         { Invoke-JavawsFallback $JnlpPath 'no main-class'; return }

    # -- 3. pick the JVM before the resources, its bitness selects the natives --
    if ($JavaHome) {
        $jvm = [pscustomobject]@{
            Path    = $JavaHome.TrimEnd('\')
            Version = 0
            Bitness = Get-ExeBitness (Join-Path $JavaHome 'bin\javaw.exe')
        }
        if (-not (Test-Path (Join-Path $jvm.Path 'bin\javaw.exe'))) { throw "No javaw.exe under $JavaHome" }
    } else {
        # Java 8 first: it runs these viewers fine and is far more common than 7.
        # 64-bit preferred, because appliances ship 64-bit native libraries.
        $jvm = Get-JavaRuntimes |
               Where-Object { $_.Version -in 7, 8 } |
               Sort-Object @{e = { $_.Bitness -eq 'x64' }; Descending = $true},
                           @{e = { $_.Version }        ; Descending = $true} |
               Select-Object -First 1
        if (-not $jvm) {
            throw 'No Java 8 or Java 7 runtime found. Install one (Temurin 8 works) or pass -JavaHome.'
        }
    }
    Write-Log "java: $($jvm.Path)  (v$($jvm.Version), $($jvm.Bitness))"

    $archOk = if ($jvm.Bitness -eq 'x86') { @('x86', 'i386', 'i586', 'i686') } else { @('amd64', 'x86_64') }

    # -- 4. collect resources for this platform --------------------------------
    $codebase = ''
    if ($jnlp.jnlp.codebase) { $codebase = ([string]$jnlp.jnlp.codebase).TrimEnd('/') }

    $mainJars  = [System.Collections.Generic.List[string]]::new()
    $otherJars = [System.Collections.Generic.List[string]]::new()
    $props     = [ordered]@{}

    foreach ($res in @($jnlp.jnlp.resources)) {
        if (-not $res) { continue }
        $osAttr   = $res.GetAttribute('os')
        $archAttr = $res.GetAttribute('arch')
        if ($osAttr   -and $osAttr -notmatch '^Windows')  { continue }
        if ($archAttr -and ($archAttr -notin $archOk))    { continue }

        foreach ($j in @($res.jar)) {
            if (-not $j.href) { continue }
            if ($j.main -eq 'true') { $mainJars.Add($j.href) } else { $otherJars.Add($j.href) }
        }
        foreach ($n in @($res.nativelib)) { if ($n.href) { $otherJars.Add($n.href) } }
        foreach ($p in @($res.property))  { if ($p.name)  { $props[$p.name] = $p.value } }
    }

    $hrefs = @($mainJars) + @($otherJars) | Select-Object -Unique   # main jar first on the classpath
    if (-not $hrefs) { throw "The JNLP lists no JARs for Windows/$($archOk[0])." }

    # -- 5. download, cached per host ------------------------------------------
    # Per host, because different appliances publish same-named JARs with
    # different contents (avctKVMIOWin64.jar from an iDRAC != from a DSR switch).
    $firstUrl = if ($hrefs[0] -match '^https?://') { $hrefs[0] } else { "$codebase/$($hrefs[0])" }
    $hostKey  = ([Uri]$firstUrl).Host -replace '[^\w\.\-]', '_'
    $libs = Join-Path $root "lib\$hostKey"
    $nat  = Join-Path $root "natives\$hostKey\$($archOk[0])"
    New-Item -ItemType Directory -Force -Path $libs, $nat | Out-Null
    Write-Log "host: $hostKey  |  main-class: $mainClass"

    $jarFiles = [System.Collections.Generic.List[string]]::new()
    foreach ($h in $hrefs) {
        $url  = if ($h -match '^https?://') { $h } else { "$codebase/$h" }
        $name = [IO.Path]::GetFileName(([Uri]$url).AbsolutePath)
        $file = Join-Path $libs $name
        if (-not (Test-Path $file)) {
            Write-Log "downloading $name"
            Get-RemoteFile -Url $url -OutFile $file
        }
        $jarFiles.Add($file)
    }

    # -- 6. unpack native libraries --------------------------------------------
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    foreach ($f in $jarFiles) {
        $zip = [IO.Compression.ZipFile]::OpenRead($f)
        try {
            foreach ($e in $zip.Entries) {
                if ($e.Name -like '*.dll') {
                    $out = Join-Path $nat $e.Name
                    if (-not (Test-Path $out) -or (Get-Item $out).Length -ne $e.Length) {
                        [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $out, $true)
                        Write-Log "native: $($e.Name)"
                    }
                }
            }
        } finally { $zip.Dispose() }
    }

    # -- 7. optional per-process TLS relaxation --------------------------------
    $secProps = $null
    if ($LegacyTls) {
        # Overrides only the properties named here, only for this JVM process.
        # The JRE's own lib/security/java.security file is never touched.
        $secProps = Join-Path $root 'legacy-tls.properties'
        @(
            '# Generated by Launch-JNLP.ps1 -LegacyTls'
            '# Same list as the Java 8 default, minus TLSv1 and TLSv1.1.'
            'jdk.tls.disabledAlgorithms=SSLv3, RC4, DES, MD5withRSA, DH keySize < 1024, EC keySize < 224, 3DES_EDE_CBC, anon, NULL'
            'jdk.certpath.disabledAlgorithms=MD2, MD5, RSA keySize < 1024'
        ) | Set-Content -LiteralPath $secProps -Encoding ASCII
        Write-Log 'legacy TLS enabled for this process only'
    }

    # -- 8. build the command line ---------------------------------------------
    $exe     = if ($Console) { 'bin\java.exe' } else { 'bin\javaw.exe' }
    $javaExe = Join-Path $jvm.Path $exe

    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($k in $props.Keys) { $parts.Add((ConvertTo-CmdArg "-D$k=$($props[$k])")) }
    $parts.Add((ConvertTo-CmdArg "-Djava.library.path=$nat"))
    if ($secProps) {
        $uri = ([Uri](Get-Item $secProps).FullName).AbsoluteUri
        $parts.Add((ConvertTo-CmdArg "-Djava.security.properties=$uri"))
    }
    $parts.Add('-Xmx512m')
    $parts.Add('-cp')
    $parts.Add((ConvertTo-CmdArg (($jarFiles) -join ';')))
    $parts.Add($mainClass)
    foreach ($a in @($jnlp.jnlp.'application-desc'.argument)) { $parts.Add((ConvertTo-CmdArg ([string]$a))) }

    $cmdLine = $parts -join ' '
    Write-Log ('args: ' + ($cmdLine -replace '(?<=(?i:password|passwd|pwd)=)[^"\s]+', '***'))

    if ($DryRun) { Write-Log 'dry run: not started.' 'Yellow'; return }

    if ($Console) {
        Start-Process -FilePath $javaExe -ArgumentList $cmdLine -NoNewWindow -Wait
    } else {
        # Detached, so the viewer outlives this script.
        Start-Process -FilePath $javaExe -ArgumentList $cmdLine
    }
    Write-Log 'launched.' 'Green'
}
catch {
    Show-Error $_.Exception.Message
    exit 1
}
