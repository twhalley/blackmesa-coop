<#
.SYNOPSIS
    Private Black Mesa co-op server (SourceCoop) on Windows.

.DESCRIPTION
    One script: it installs whatever is missing, starts the server and shows
    what to tell your friends. Normally started by double-clicking
    Start-Windows-Server.cmd in the folder above this one.

        Start-Windows-Server.cmd                 start (installs first if needed)
        Start-Windows-Server.cmd start -Fresh    start the campaign from the beginning
        Start-Windows-Server.cmd start -Map bm_c1a0a
        Start-Windows-Server.cmd update          after a game update
        Start-Windows-Server.cmd info            show the join details again

    Settings live in windows\config.env, created on the first run.
    Written for Windows PowerShell 5.1, which every Windows 10 and 11 PC has.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('start', 'update', 'info', 'help')]
    [string]$Command = 'start',

    # Start on this map instead of where the campaign was left.
    [string]$Map = '',

    # Start the campaign from its first map.
    [switch]$Fresh
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
# Invoke-WebRequest is many times slower with its progress bar switched on.
$ProgressPreference = 'SilentlyContinue'
# Windows PowerShell 5.1 does not offer TLS 1.2 by default on older systems.
[System.Net.ServicePointManager]::SecurityProtocol =
    [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12

$script:RepoRoot     = Split-Path -Parent $PSScriptRoot
$script:ConfigFile   = Join-Path $PSScriptRoot 'config.env'
$script:VersionsFile = Join-Path $script:RepoRoot 'versions.env'
$script:XenFixDir    = Join-Path $PSScriptRoot 'xen-fix'
$script:PinsDir      = Join-Path (Join-Path $script:RepoRoot 'container') 'pins'
$script:ServerAppId  = '346680'    # Black Mesa Dedicated Server
$script:ClientAppId  = '362890'    # Black Mesa (the game)
$script:SteamCmdUrl  = 'https://steamcdn-a.akamaihd.net/client/installer/steamcmd.zip'
$script:FirstMap     = 'bm_c0a0a'
$script:NeededGB     = 40

# --- small helpers ---------------------------------------------------------------

function Say([string]$Text)  { Write-Host $Text }
function Step([string]$Text) { Write-Host "[bmcoop] $Text" -ForegroundColor Cyan }
function Warn([string]$Text) { Write-Host "[bmcoop] $Text" -ForegroundColor Yellow }

function Test-IsWindows { return ($env:OS -eq 'Windows_NT') }

function Get-Sha256([string]$Path) {
    return (Get-FileHash -Algorithm SHA256 -LiteralPath $Path).Hash.ToLowerInvariant()
}

# Reads a file while another program (the server) still has it open for writing.
function Read-SharedText([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $stream = $null
    $reader = $null
    try {
        $stream = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $reader = New-Object System.IO.StreamReader($stream)
        return $reader.ReadToEnd()
    } catch {
        return ''
    } finally {
        if ($null -ne $reader) { $reader.Dispose() }
        if ($null -ne $stream) { $stream.Dispose() }
    }
}

# Game config files must be plain text without a byte-order mark.
function Write-TextFile([string]$Path, [string[]]$Lines) {
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, (($Lines -join "`r`n") + "`r`n"), $encoding)
}

# KEY=value files (config.env, versions.env). Quotes around a value are optional.
function Read-KeyValueFile([string]$Path) {
    $map = @{}
    if (-not (Test-Path -LiteralPath $Path)) { return $map }
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        $text = $line.Trim()
        if ($text -eq '' -or $text.StartsWith('#')) { continue }
        $eq = $text.IndexOf('=')
        if ($eq -lt 1) { continue }
        $key = $text.Substring(0, $eq).Trim()
        $value = $text.Substring($eq + 1).Trim()
        if ($value.Length -ge 2 -and $value.StartsWith('"') -and $value.EndsWith('"')) {
            $value = $value.Substring(1, $value.Length - 2)
        }
        $map[$key] = $value
    }
    return $map
}

# "<sha256>  <file name>" lines, as written by sha256sum.
function Read-ChecksumFile([string]$Path) {
    $map = @{}
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        $m = [regex]::Match($line, '^([0-9a-fA-F]{64})\s+\*?(\S+)\s*$')
        if ($m.Success) { $map[$m.Groups[2].Value] = $m.Groups[1].Value.ToLowerInvariant() }
    }
    return $map
}

function Test-Checksums([string]$Folder, $Sums) {
    if ($Sums.Count -eq 0) { return $false }
    foreach ($name in @($Sums.Keys)) {
        $file = Join-Path $Folder $name
        if (-not (Test-Path -LiteralPath $file)) { return $false }
        if ((Get-Sha256 $file) -ne $Sums[$name]) { return $false }
    }
    return $true
}

function New-Password {
    # 32 characters, so one random byte maps to one character without bias.
    $alphabet = 'abcdefghijkmnpqrstuvwxyz23456789'
    $bytes = New-Object byte[] 12
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $chars = foreach ($b in $bytes) { $alphabet[$b % 32] }
    $text = -join $chars
    return ('{0}-{1}-{2}' -f $text.Substring(0, 4), $text.Substring(4, 4), $text.Substring(8, 4))
}

# --- settings --------------------------------------------------------------------

function Get-Settings {
    $settings = @{
        DATA_DIR          = ''
        PORT              = '27016'
        MAX_PLAYERS       = '8'
        SERVER_NAME       = 'Black Mesa co-op'
        SERVER_PASSWORD   = ''
        ADMINS            = ''
        PUBLIC_LISTING    = 'off'
        AUTO_PORT_FORWARD = 'on'
        CLIENT_GAME_DIR   = ''
    }
    $file = Read-KeyValueFile $script:ConfigFile
    foreach ($key in @($file.Keys)) { $settings[$key] = $file[$key] }
    return $settings
}

# These values end up inside a .cfg file or on a command line, where a quote,
# a semicolon or a space would be read as the start of something else.
function Assert-Settings($Settings) {
    if ($Settings['SERVER_PASSWORD'] -notmatch '^[A-Za-z0-9._~+=-]{6,64}$') {
        throw 'SERVER_PASSWORD in windows\config.env must be 6 to 64 characters from A-Z a-z 0-9 . _ ~ + = -  (the server will not start without a password).'
    }
    if ($Settings['SERVER_NAME'] -notmatch "^[A-Za-z0-9 ._:,'()!+=-]{1,60}$") {
        throw "SERVER_NAME in windows\config.env may only contain letters, digits, spaces and . _ : , ' ( ) ! + = -"
    }
    if ($Settings['PORT'] -notmatch '^[0-9]{4,5}$' -or [int]$Settings['PORT'] -lt 1024 -or [int]$Settings['PORT'] -gt 65535) {
        throw 'PORT in windows\config.env must be a number between 1024 and 65535.'
    }
    if ($Settings['MAX_PLAYERS'] -notmatch '^[0-9]{1,2}$' -or [int]$Settings['MAX_PLAYERS'] -lt 1 -or [int]$Settings['MAX_PLAYERS'] -gt 30) {
        throw 'MAX_PLAYERS in windows\config.env must be a number from 1 to 30.'
    }
    foreach ($key in 'PUBLIC_LISTING', 'AUTO_PORT_FORWARD') {
        if ($Settings[$key] -ne 'on' -and $Settings[$key] -ne 'off') { throw "$key in windows\config.env must be on or off." }
    }
    if (-not $Settings['DATA_DIR']) { throw 'DATA_DIR in windows\config.env is empty. Set it to a folder with about 40 GB free, e.g. D:\BlackMesaCoop' }
    if ($Settings['DATA_DIR'] -notmatch '^[A-Za-z]:\\[A-Za-z0-9 _.()\\-]*$' -and (Test-IsWindows)) {
        throw 'DATA_DIR in windows\config.env must be a plain path such as D:\BlackMesaCoop (letters, digits, spaces, _ . - and brackets only).'
    }
    if (Test-IsWindows) {
        $drive = [System.IO.Path]::GetPathRoot($Settings['DATA_DIR'])
        if (-not (Test-Path -LiteralPath $drive)) {
            throw "DATA_DIR in windows\config.env is on drive $drive which this PC does not have. Change it to a folder on a drive with about 40 GB free."
        }
    }
}

function Get-AdminIds($Settings) {
    $ids = @()
    foreach ($id in ($Settings['ADMINS'] -split '\s+')) {
        if ($id -eq '') { continue }
        if ($id -notmatch '^(STEAM_[0-5]:[01]:[0-9]{1,10}|\[U:1:[0-9]{1,10}\])$') {
            throw "ADMINS entry '$id' in windows\config.env is not a Steam ID. It looks like [U:1:12345678] or STEAM_0:1:12345678."
        }
        $ids += $id
    }
    return $ids
}

# --- finding the game ------------------------------------------------------------

function Get-SteamLibraries {
    $roots = New-Object System.Collections.Generic.List[string]
    if (Test-IsWindows) {
        foreach ($key in 'HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam') {
            $props = Get-ItemProperty -Path $key -ErrorAction SilentlyContinue
            if ($null -eq $props) { continue }
            foreach ($name in 'SteamPath', 'InstallPath') {
                $prop = $props.PSObject.Properties[$name]
                if ($null -ne $prop -and $prop.Value) { $roots.Add(([string]$prop.Value).Replace('/', '\')) }
            }
        }
        $programFiles = ${env:ProgramFiles(x86)}
        if ($programFiles) { $roots.Add((Join-Path $programFiles 'Steam')) }
    }
    $seen = @{}
    $libraries = @()
    foreach ($root in $roots) {
        if (-not $root -or -not (Test-Path -LiteralPath $root)) { continue }
        $candidates = @($root)
        $vdf = Join-Path (Join-Path $root 'steamapps') 'libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf) {
            foreach ($m in [regex]::Matches([System.IO.File]::ReadAllText($vdf), '"path"\s+"([^"]+)"')) {
                $candidates += $m.Groups[1].Value.Replace('\\', '\')
            }
        }
        foreach ($candidate in $candidates) {
            # Steam can keep listing a library whose drive is unplugged or gone, and
            # Join-Path stops with "Cannot find drive" on a drive that is not there.
            if (-not (Test-Path -LiteralPath $candidate)) { continue }
            $key = $candidate.TrimEnd('\').ToLowerInvariant()
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            $libraries += $candidate.TrimEnd('\')
        }
    }
    return $libraries
}

# The Black Mesa game folder (...\steamapps\common\Black Mesa), or '' if not found.
function Find-ClientGame {
    foreach ($library in @(Get-SteamLibraries)) {
        $apps = Join-Path $library 'steamapps'
        $manifest = Join-Path $apps ('appmanifest_{0}.acf' -f $script:ClientAppId)
        if (-not (Test-Path -LiteralPath $manifest)) { continue }
        $folder = 'Black Mesa'
        $m = [regex]::Match([System.IO.File]::ReadAllText($manifest), '"installdir"\s+"([^"]+)"')
        if ($m.Success) { $folder = $m.Groups[1].Value }
        $game = Join-Path (Join-Path $apps 'common') $folder
        if (Test-Path -LiteralPath (Join-Path (Join-Path $game 'bms') 'steam.inf')) { return $game }
    }
    return ''
}

function Resolve-ClientGame($Settings) {
    $game = $Settings['CLIENT_GAME_DIR']
    if (-not $game) { $game = Find-ClientGame }
    if (-not $game -or -not (Test-Path -LiteralPath $game) -or -not (Test-Path -LiteralPath (Join-Path (Join-Path $game 'bms') 'steam.inf'))) {
        throw ('Black Mesa (the game) was not found on this PC. Install it through Steam and start it once, then run this again. ' +
               'The server takes its maps from the game so that they match what players have. ' +
               'If it is installed somewhere unusual, set CLIENT_GAME_DIR in windows\config.env to its folder (...\steamapps\common\Black Mesa).')
    }
    return $game
}

function Get-PatchVersion([string]$BmsFolder) {
    $inf = Join-Path $BmsFolder 'steam.inf'
    if (-not (Test-Path -LiteralPath $inf)) { return '' }
    $m = [regex]::Match([System.IO.File]::ReadAllText($inf), '(?m)^PatchVersion=(\S+)')
    if ($m.Success) { return $m.Groups[1].Value }
    return ''
}

# --- first run -------------------------------------------------------------------

function Initialize-Config {
    if (Test-Path -LiteralPath $script:ConfigFile) { return }
    Step 'First run: creating your settings'
    $client = Find-ClientGame
    # Same drive as the game: that is where a Steam library has room. A short
    # path at the top of the drive avoids trouble with long or unusual paths.
    $root = ''
    if ($client) { $root = [System.IO.Path]::GetPathRoot($client) }
    if (-not $root) { $root = $env:SystemDrive + '\' }
    $dataDir = Join-Path $root 'BlackMesaCoop'
    $lines = @(
        '# Settings for the Windows co-op server. Open with Notepad, change, save,',
        '# then start the server again. KEY=value, no spaces around "=".',
        '',
        '# Where the server files live. Needs about 40 GB free.',
        "DATA_DIR=$dataDir",
        '',
        '# The one UDP port to forward on the router. 27016 and not the usual 27015,',
        '# because the game itself can take 27015 when it runs on the same PC.',
        'PORT=27016',
        '',
        'SERVER_NAME="Black Mesa co-op"',
        'MAX_PLAYERS=8',
        '',
        '# Everyone needs this to join. 6 to 64 characters from A-Z a-z 0-9 . _ ~ + = -',
        ('SERVER_PASSWORD=' + (New-Password)),
        '',
        '# Optional: Steam IDs that get in-game admin rights, separated by spaces.',
        '# Join the server, type "status" in the server window and copy your uniqueid,',
        '# e.g. ADMINS="[U:1:12345678]"',
        'ADMINS=',
        '',
        '# off: the server is not in the public server list and ignores server-browser',
        '# queries, so only people you give the address and password to can find it.',
        'PUBLIC_LISTING=off',
        '',
        '# on: ask the router to forward the port by itself (UPnP) while the server',
        '# runs. off: you forward the port on the router yourself (UDP only).',
        'AUTO_PORT_FORWARD=on',
        '',
        '# The Black Mesa game on this PC (...\steamapps\common\Black Mesa). Only read,',
        '# never changed. Leave empty to find it through Steam automatically.',
        'CLIENT_GAME_DIR='
    )
    Write-TextFile $script:ConfigFile $lines
    Say "  Settings saved to $($script:ConfigFile)"
    Say "  Server files will go to $dataDir"
}

function Assert-FreeSpace([string]$DataDir, [int]$NeededGB) {
    try {
        $root = [System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($DataDir))
        $freeGB = [math]::Floor((New-Object System.IO.DriveInfo($root)).AvailableFreeSpace / 1GB)
    } catch {
        return
    }
    if ($freeGB -lt $NeededGB) {
        throw "Not enough free space on $root for the server: it needs about $NeededGB GB and $freeGB GB is free. Free some space, or set DATA_DIR in windows\config.env to a folder on a bigger drive (for example D:\BlackMesaCoop)."
    }
}

# --- downloads -------------------------------------------------------------------

# Downloads once into the cache and refuses the file unless its SHA-256 matches
# the pinned value in versions.env.
function Get-VerifiedDownload([string]$Url, [string]$Sha256, [string]$Destination) {
    if (-not $Sha256) { throw "No pinned SHA-256 for $Url in versions.env." }
    if (-not $Url.StartsWith('https://')) { throw "Refusing a download that is not https: $Url" }
    $want = $Sha256.ToLowerInvariant()
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Destination) | Out-Null
    if (Test-Path -LiteralPath $Destination) {
        if ((Get-Sha256 $Destination) -eq $want) { return }
        Warn "cached $(Split-Path -Leaf $Destination) does not match its checksum, downloading it again"
        Remove-Item -LiteralPath $Destination -Force
    }
    $part = "$Destination.part"
    $done = $false
    for ($attempt = 1; $attempt -le 3 -and -not $done; $attempt++) {
        try {
            Step "downloading $Url"
            Invoke-WebRequest -Uri $Url -OutFile $part -UseBasicParsing
            $done = $true
        } catch {
            Warn "download attempt $attempt failed: $($_.Exception.Message)"
            Start-Sleep -Seconds 3
        }
    }
    if (-not $done) { throw "Could not download $Url. Check your internet connection and start again." }
    $got = Get-Sha256 $part
    if ($got -ne $want) {
        Remove-Item -LiteralPath $part -Force
        throw "Checksum mismatch for ${Url}: expected $want, got $got. Nothing from it was installed."
    }
    Move-Item -LiteralPath $part -Destination $Destination -Force
}

# Unpacks a zip over an existing folder. Refuses entries that would land
# outside the target folder.
function Expand-Zip([string]$ZipFile, [string]$Destination) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $separator = [System.IO.Path]::DirectorySeparatorChar
    $target = [System.IO.Path]::GetFullPath($Destination)
    $prefix = $target.TrimEnd($separator) + $separator
    [System.IO.Directory]::CreateDirectory($target) | Out-Null
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipFile)
    try {
        foreach ($entry in $zip.Entries) {
            $relative = $entry.FullName.Replace('/', $separator)
            $path = [System.IO.Path]::GetFullPath((Join-Path $target $relative))
            if (-not $path.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                throw "Archive entry would land outside the target folder: $($entry.FullName)"
            }
            if ($entry.FullName.EndsWith('/')) {
                [System.IO.Directory]::CreateDirectory($path) | Out-Null
                continue
            }
            [System.IO.Directory]::CreateDirectory((Split-Path -Parent $path)) | Out-Null
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $path, $true)
        }
    } finally {
        $zip.Dispose()
    }
}

# --- the dedicated server ----------------------------------------------------------

function Get-ServerManifest([string]$ServerDir) {
    return (Join-Path (Join-Path $ServerDir 'steamapps') ('appmanifest_{0}.acf' -f $script:ServerAppId))
}

function Test-ServerInstalled([string]$ServerDir) {
    $program = Join-Path $ServerDir 'srcds.exe'
    if (-not (Test-Path -LiteralPath $program)) { return $false }
    # Empty: the stand-in that Invoke-Start puts there for the firewall rule.
    if ((Get-Item -LiteralPath $program).Length -eq 0) { return $false }
    $manifest = Get-ServerManifest $ServerDir
    if (-not (Test-Path -LiteralPath $manifest)) { return $false }
    # StateFlags 4 is Steam's "fully installed".
    return [regex]::IsMatch([System.IO.File]::ReadAllText($manifest), '"StateFlags"\s+"4"')
}

function Install-SteamCmd([string]$DataDir) {
    $folder = Join-Path $DataDir 'steamcmd'
    $exe = Join-Path $folder 'steamcmd.exe'
    if (Test-Path -LiteralPath $exe) { return $exe }
    # Straight from Valve, as in Valve's own instructions. It is not pinned to a
    # checksum because SteamCMD replaces itself with the current version anyway.
    Step 'downloading SteamCMD from Valve'
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    $zip = Join-Path $folder 'steamcmd.zip'
    Invoke-WebRequest -Uri $script:SteamCmdUrl -OutFile $zip -UseBasicParsing
    Expand-Zip $zip $folder
    if (-not (Test-Path -LiteralPath $exe)) { throw 'SteamCMD did not unpack as expected.' }
    return $exe
}

# Installs or updates the Black Mesa dedicated server (anonymous Steam login).
# "validate" re-checks every file and puts back any that differ, which also
# undoes the map sync; it is for the first install only.
function Update-Server([string]$DataDir, [switch]$Validate) {
    $exe = Install-SteamCmd $DataDir
    $serverDir = Join-Path $DataDir 'server'
    New-Item -ItemType Directory -Force -Path $serverDir | Out-Null
    $arguments = '+force_install_dir "{0}" +login anonymous +app_update {1}' -f $serverDir, $script:ServerAppId
    if ($Validate) { $arguments += ' validate' }
    $arguments += ' +quit'
    $code = -1
    # SteamCMD can exit with an error on the run in which it updates itself, so retry.
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $process = Start-Process -FilePath $exe -ArgumentList $arguments -WorkingDirectory (Split-Path -Parent $exe) -NoNewWindow -Wait -PassThru
        $code = $process.ExitCode
        if ($code -eq 0 -and (Test-ServerInstalled $serverDir)) { return }
        Warn "SteamCMD attempt $attempt ended with code $code, trying again"
        Start-Sleep -Seconds 5
    }
    if (Test-ServerInstalled $serverDir) {
        Warn "SteamCMD reported an error (code $code), but the server files are complete. Carrying on."
        return
    }
    throw 'SteamCMD could not install the Black Mesa dedicated server. Check your internet connection and free disk space, then start again: the download carries on from where it stopped.'
}

# The dedicated-server download can lag behind the game: after the Nov 2026
# update the game received patched maps that the server download did not, and a
# player is refused with "your map differs from the server's" when the two
# disagree. Every player's game carries the same map archives, so the server
# takes its maps from the game installed on this PC.
function Sync-Maps([string]$ClientGame, [string]$ServerDir) {
    $clientBms = Join-Path $ClientGame 'bms'
    $serverBms = Join-Path $ServerDir 'bms'
    $clientVersion = Get-PatchVersion $clientBms
    $serverVersion = Get-PatchVersion $serverBms
    if ($clientVersion -ne $serverVersion) {
        Warn "maps NOT synced: the game on this PC is version $clientVersion and the server is version $serverVersion."
        Warn 'If the game is the newer one, it has updated: read "After a game update" in README.md before running "Start-Windows-Server.cmd update", which is only right once SourceCoop supports the new version.'
        Warn 'If the game is the older one: update it in Steam, then start the server again.'
        return $false
    }
    Step 'comparing the server''s maps with the game on this PC (a few minutes the first time)'
    $sources = @(Get-ChildItem -LiteralPath $clientBms -Filter 'bms_maps_*.vpk' -File) +
               @(Get-ChildItem -LiteralPath $clientBms -Filter 'bms_maps.vpk.sound.cache' -File)
    $copied = 0
    foreach ($source in $sources) {
        $destination = Join-Path $serverBms $source.Name
        $same = $false
        if (Test-Path -LiteralPath $destination) {
            $existing = Get-Item -LiteralPath $destination
            if ($existing.Length -eq $source.Length) {
                if ($existing.LastWriteTimeUtc -eq $source.LastWriteTimeUtc) {
                    $same = $true    # copied from this very file on an earlier run
                } elseif ((Get-Sha256 $source.FullName) -eq (Get-Sha256 $destination)) {
                    $same = $true
                    $existing.LastWriteTimeUtc = $source.LastWriteTimeUtc    # so the next check is instant
                }
            }
        }
        if ($same) { continue }
        $temporary = "$destination.bmcoop-tmp"
        Copy-Item -LiteralPath $source.FullName -Destination $temporary -Force
        Move-Item -LiteralPath $temporary -Destination $destination -Force
        (Get-Item -LiteralPath $destination).LastWriteTimeUtc = $source.LastWriteTimeUtc
        $copied++
        Step "map archive updated from the game: $($source.Name)"
    }
    if ($copied -eq 0) { Step 'server maps match the game on this PC' }
    else { Step "$copied map archive(s) copied from the game" }
    return $true
}

# --- add-ons: Metamod:Source, SourceMod, SourceCoop ----------------------------------

function Get-AddonsMarker([string]$ServerDir) {
    return (Join-Path (Join-Path (Join-Path $ServerDir 'bms') 'addons') 'bmcoop-installed.env')
}

function Test-AddonsCurrent([string]$ServerDir, $Pins) {
    $installed = Read-KeyValueFile (Get-AddonsMarker $ServerDir)
    foreach ($pair in @(@('metamod', 'METAMOD_VERSION'), @('sourcemod', 'SOURCEMOD_VERSION'), @('sourcecoop', 'SOURCECOOP_VERSION'))) {
        if (-not $installed.ContainsKey($pair[0])) { return $false }
        if ($installed[$pair[0]] -ne $Pins[$pair[1]]) { return $false }
    }
    return $true
}

# Re-runnable: the add-on folders are removed and unpacked afresh each time, so
# nothing from an older version lingers. Saved equipment and logs are kept.
function Install-Addons([string]$DataDir, $Pins) {
    foreach ($key in 'METAMOD_VERSION', 'METAMOD_WINDOWS_URL', 'METAMOD_WINDOWS_SHA256',
                     'SOURCEMOD_VERSION', 'SOURCEMOD_WINDOWS_URL', 'SOURCEMOD_WINDOWS_SHA256',
                     'SOURCECOOP_VERSION', 'SOURCECOOP_URL', 'SOURCECOOP_SHA256') {
        if (-not $Pins.ContainsKey($key) -or -not $Pins[$key]) { throw "versions.env has no $key. Download the project again." }
    }
    $game = Join-Path (Join-Path $DataDir 'server') 'bms'
    if (-not (Test-Path -LiteralPath (Join-Path $game 'gameinfo.txt'))) { throw "$game is not a game folder (no gameinfo.txt)." }

    $cache = Join-Path $DataDir 'cache'
    $metamodZip    = Join-Path $cache ([System.IO.Path]::GetFileName($Pins['METAMOD_WINDOWS_URL']))
    $sourcemodZip  = Join-Path $cache ([System.IO.Path]::GetFileName($Pins['SOURCEMOD_WINDOWS_URL']))
    $sourcecoopZip = Join-Path $cache ([System.IO.Path]::GetFileName($Pins['SOURCECOOP_URL']))
    Get-VerifiedDownload $Pins['METAMOD_WINDOWS_URL']   $Pins['METAMOD_WINDOWS_SHA256']   $metamodZip
    Get-VerifiedDownload $Pins['SOURCEMOD_WINDOWS_URL'] $Pins['SOURCEMOD_WINDOWS_SHA256'] $sourcemodZip
    Get-VerifiedDownload $Pins['SOURCECOOP_URL']        $Pins['SOURCECOOP_SHA256']        $sourcecoopZip

    Step ("installing Metamod:Source {0}, SourceMod {1}, SourceCoop {2}" -f $Pins['METAMOD_VERSION'], $Pins['SOURCEMOD_VERSION'], $Pins['SOURCECOOP_VERSION'])

    $addons    = Join-Path $game 'addons'
    $sourcemod = Join-Path $addons 'sourcemod'
    $saves     = Join-Path (Join-Path (Join-Path $sourcemod 'data') 'srccoop') 'savedata'
    $logs      = Join-Path $sourcemod 'logs'

    # Carry saved equipment and logs across the reinstall.
    $keep = Join-Path (Join-Path $DataDir 'run') 'keep'
    if (Test-Path -LiteralPath $keep) { Remove-Item -LiteralPath $keep -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $keep | Out-Null
    if (Test-Path -LiteralPath $saves) { Copy-Item -LiteralPath $saves -Destination (Join-Path $keep 'savedata') -Recurse -Force }
    if (Test-Path -LiteralPath $logs)  { Copy-Item -LiteralPath $logs  -Destination (Join-Path $keep 'logs') -Recurse -Force }

    # The marker goes first: if a removal fails half-way, the next start must
    # not take the add-ons for installed.
    foreach ($old in (Get-AddonsMarker (Join-Path $DataDir 'server')), (Join-Path $addons 'metamod'), (Join-Path $addons 'metamod.vdf'),
                     (Join-Path $addons 'metamod_x64.vdf'), $sourcemod, (Join-Path (Join-Path $game 'cfg') 'sourcemod')) {
        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Recurse -Force }
    }
    Expand-Zip $metamodZip $game
    Expand-Zip $sourcemodZip $game
    Expand-Zip $sourcecoopZip $game

    New-Item -ItemType Directory -Force -Path $saves | Out-Null
    New-Item -ItemType Directory -Force -Path $logs | Out-Null
    $keptSaves = Join-Path $keep 'savedata'
    $keptLogs  = Join-Path $keep 'logs'
    if (Test-Path -LiteralPath $keptSaves) { Copy-Item -Path (Join-Path $keptSaves '*') -Destination $saves -Recurse -Force }
    if (Test-Path -LiteralPath $keptLogs)  { Copy-Item -Path (Join-Path $keptLogs '*')  -Destination $logs -Recurse -Force }
    Remove-Item -LiteralPath $keep -Recurse -Force

    if (-not (Test-Path -LiteralPath (Join-Path $addons 'metamod.vdf'))) { throw 'Metamod:Source did not unpack as expected (no addons\metamod.vdf).' }
    if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $sourcemod 'plugins') 'srccoop.smx'))) { throw 'SourceCoop did not unpack as expected (no plugins\srccoop.smx).' }

    # SourceMod would otherwise fetch gamedata updates by itself and change a
    # pinned install behind our back.
    $core = Join-Path (Join-Path $sourcemod 'configs') 'core.cfg'
    $text = [System.IO.File]::ReadAllText($core)
    $text = [regex]::Replace($text, '(?m)^(\s*"DisableAutoUpdate"\s+)"no"', '$1"yes"')
    if (-not [regex]::IsMatch($text, '(?m)^\s*"DisableAutoUpdate"\s+"yes"')) { throw "Could not switch off SourceMod's auto-update in core.cfg." }
    [System.IO.File]::WriteAllText($core, $text, (New-Object System.Text.UTF8Encoding($false)))

    # SourceCoop 1.7-beta1 refers to checkpoint entities that the Nov 2026 maps
    # no longer contain in four Xen map configs, which breaks those maps
    # (SourceCoop issues #378 and #381). The corrected files in windows\xen-fix
    # are those four configs with upstream pull request #382 applied. They are
    # only used when the installed files are exactly the known-broken ones, so a
    # later SourceCoop release that ships its own fix is left alone.
    $xenFix = 'skipped-files-differ'
    $edt = Join-Path (Join-Path $sourcemod 'data') 'srccoop'
    $before = Read-ChecksumFile (Join-Path $script:PinsDir 'sourcecoop-xen-fix.before.sha256')
    $after  = Read-ChecksumFile (Join-Path $script:PinsDir 'sourcecoop-xen-fix.after.sha256')
    if (Test-Checksums $edt $after) {
        $xenFix = 'applied'
    } elseif (Test-Checksums $edt $before) {
        if (Test-Checksums $script:XenFixDir $after) {
            foreach ($name in @($after.Keys)) {
                Copy-Item -LiteralPath (Join-Path $script:XenFixDir $name) -Destination (Join-Path $edt $name) -Force
            }
            if (-not (Test-Checksums $edt $after)) { throw 'The Xen checkpoint fix produced unexpected files.' }
            $xenFix = 'applied'
            Step 'applied the Xen checkpoint fix (SourceCoop pull request #382) to four map configs'
        } else {
            $xenFix = 'skipped-fix-files-damaged'
            Warn 'The files in windows\xen-fix are not the expected ones, so four Xen maps keep their broken checkpoints. Download the project again as a ZIP to repair this.'
        }
    } else {
        Step 'Xen map configs are not the known-broken versions, leaving them as shipped'
    }

    # Chapter openers. This replaces the stock list of deathmatch maps, which the
    # server would otherwise move to when the campaign ends.
    Write-TextFile (Join-Path (Join-Path $game 'cfg') 'mapcycle.txt') @(
        'bm_c0a0a', 'bm_c1a0a', 'bm_c1a1a', 'bm_c1a2a', 'bm_c1a3a', 'bm_c1a4a', 'bm_c2a1a', 'bm_c2a2a', 'bm_c2a3a',
        'bm_c2a4a', 'bm_c2a4e', 'bm_c2a5a', 'bm_c3a1a', 'bm_c3a2a', 'bm_c4a1a', 'bm_c4a2a', 'bm_c4a3a')

    Write-TextFile (Get-AddonsMarker (Join-Path $DataDir 'server')) @(
        '# Written by bmcoop''s installer.',
        ('metamod=' + $Pins['METAMOD_VERSION']),
        ('sourcemod=' + $Pins['SOURCEMOD_VERSION']),
        ('sourcecoop=' + $Pins['SOURCECOOP_VERSION']),
        "xen_fix=$xenFix",
        'platform=windows')
    Step 'add-ons installed'
}

# --- server settings -----------------------------------------------------------------

# Rewritten on every start so windows\config.env stays the single place to edit.
function Write-ServerConfig([string]$ServerDir, $Settings) {
    $game = Join-Path $ServerDir 'bms'
    $cfg = Join-Path $game 'cfg'
    Write-TextFile (Join-Path $cfg 'bmcoop.cfg') @(
        '// Written by bmcoop on every start. Edit windows\config.env, not this file.',
        '// For settings of your own, add lines to server.cfg below its "exec bmcoop.cfg".',
        ('hostname "{0}"' -f $Settings['SERVER_NAME']),
        ('sv_password "{0}"' -f $Settings['SERVER_PASSWORD']),
        'rcon_password ""            // empty: every remote-console login fails',
        'sv_lan 0',
        'sv_allowupload 0            // players may not upload files to the server',
        'sv_downloadurl ""',
        '',
        '// Co-op rules, as SourceCoop expects them.',
        'mp_teamplay 1',
        'mp_friendlyfire 0',
        'mp_forcerespawn 1',
        'mp_fraglimit 0',
        'mp_timelimit 0',
        'mp_mapcycle_empty_timeout_seconds 0   // an empty server stays on its map',
        'sv_alltalk 1',
        'sv_cheats 0')

    # server.cfg is executed on every map change; make sure ours is applied by it.
    $serverCfg = Join-Path $cfg 'server.cfg'
    $existing = @()
    if (Test-Path -LiteralPath $serverCfg) { $existing = @([System.IO.File]::ReadAllLines($serverCfg)) }
    if (-not ($existing -contains 'exec bmcoop.cfg')) {
        Write-TextFile $serverCfg ($existing + 'exec bmcoop.cfg')
    }

    # ADMINS becomes a managed block in SourceMod's admin list.
    $adminsFile = Join-Path (Join-Path (Join-Path (Join-Path $game 'addons') 'sourcemod') 'configs') 'admins_simple.ini'
    if (Test-Path -LiteralPath $adminsFile) {
        $kept = @()
        $skipping = $false
        foreach ($line in [System.IO.File]::ReadAllLines($adminsFile)) {
            if ($line.StartsWith('// >>> bmcoop admins')) { $skipping = $true }
            if (-not $skipping) { $kept += $line }
            if ($line.StartsWith('// <<< bmcoop admins')) { $skipping = $false }
        }
        $block = @('// >>> bmcoop admins (managed: edit ADMINS in windows\config.env)')
        foreach ($id in @(Get-AdminIds $Settings)) { $block += ('"{0}" "99:z"' -f $id) }
        $block += '// <<< bmcoop admins'
        Write-TextFile $adminsFile ($kept + $block)
    }
}

# --- network -------------------------------------------------------------------------

# The address this PC uses on the home network. No packet is sent: connecting a
# UDP socket only picks a route.
function Get-LanAddress {
    $udp = New-Object System.Net.Sockets.UdpClient
    try {
        $udp.Connect('192.0.2.1', 9)
        return $udp.Client.LocalEndPoint.Address.ToString()
    } catch {
        return ''
    } finally {
        $udp.Close()
    }
}

# Asks Windows which UDP ports are taken. Trying the port by binding it would
# make Windows Firewall ask whether to allow "Windows PowerShell".
function Test-UdpPortFree([int]$Port) {
    try {
        foreach ($endpoint in [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveUdpListeners()) {
            if ($endpoint.Port -eq $Port) { return $false }
        }
    } catch {
    }
    return $true
}

# Sends the first packet of the join handshake (what a game sends on "connect")
# and waits for the server's reply. This works when the server is unlisted.
function Test-ServerAnswering([string]$Address, [int]$Port, [int]$TimeoutMs = 2000) {
    $udp = New-Object System.Net.Sockets.UdpClient
    try {
        $udp.Client.ReceiveTimeout = $TimeoutMs
        $mine = New-Object byte[] 4
        (New-Object System.Random).NextBytes($mine)
        [byte[]]$packet = @(0xFF, 0xFF, 0xFF, 0xFF, 0x71) + $mine + [System.Text.Encoding]::ASCII.GetBytes('0000000000') + @(0)
        $null = $udp.Send($packet, $packet.Length, $Address, $Port)
        $remote = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        $reply = $udp.Receive([ref]$remote)
        if ($reply.Length -lt 17) { return $false }
        # header, 'A', 4 bytes, 4 bytes server challenge, then our 4 bytes echoed.
        if ($reply[0] -ne 0xFF -or $reply[1] -ne 0xFF -or $reply[2] -ne 0xFF -or $reply[3] -ne 0xFF -or $reply[4] -ne 0x41) { return $false }
        for ($i = 0; $i -lt 4; $i++) { if ($reply[13 + $i] -ne $mine[$i]) { return $false } }
        return $true
    } catch {
        return $false
    } finally {
        $udp.Close()
    }
}

# Lets the server receive connections through Windows Defender Firewall. Adding
# a rule needs administrator rights, so Windows asks for permission once.
#
# The rule covers the server program as a whole, not one port. srcds opens more
# than the game port, and for every port without a rule Windows shows its own
# "allow this app?" question. Cancel there (or any answer at all on an account
# without administrator rights) makes block rules, and a block rule beats an
# allow rule. With the whole program allowed, Windows has nothing to ask. Only
# the one UDP port is forwarded on the router, so nothing else can be reached
# from the internet.
#
# Returns $true when the rule is in place.
function Enable-FirewallRule([string]$Program) {
    if (-not (Test-IsWindows)) { return $true }
    $name = 'Black Mesa co-op server'
    # Block rules Windows made itself after an earlier Cancel. They have to go.
    $blocked = @()
    try {
        $blocked = @(Get-NetFirewallApplicationFilter -Program $Program -ErrorAction SilentlyContinue |
            Get-NetFirewallRule -ErrorAction SilentlyContinue |
            Where-Object { $_.Direction -eq 'Inbound' -and $_.Action -eq 'Block' })
    } catch {
        $blocked = @()
    }
    try {
        $rule = Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $rule) {
            $app = $rule | Get-NetFirewallApplicationFilter
            $portFilter = $rule | Get-NetFirewallPortFilter
            if ($app.Program -eq $Program -and [string]$portFilter.Protocol -eq 'Any' -and $rule.Enabled -eq 'True' -and $blocked.Count -eq 0) { return $true }
        }
    } catch {
        Warn 'Could not read the Windows firewall rules.'
        return $false
    }
    Say ''
    Say '  Windows will now ask for permission once. This adds a firewall rule that lets'
    Say '  the game server program receive connections. Choose Yes.'
    $quoted = $Program.Replace("'", "''")
    $script = "Get-NetFirewallApplicationFilter -Program '$quoted' -ErrorAction SilentlyContinue | Get-NetFirewallRule -ErrorAction SilentlyContinue | " +
              "Where-Object { `$_.Direction -eq 'Inbound' -and `$_.Action -eq 'Block' } | Remove-NetFirewallRule -ErrorAction SilentlyContinue; " +
              "Remove-NetFirewallRule -DisplayName '$name' -ErrorAction SilentlyContinue; " +
              "New-NetFirewallRule -DisplayName '$name' -Direction Inbound -Action Allow -Program '$quoted' -Profile Any | Out-Null"
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($script))
    try {
        $process = Start-Process -FilePath 'powershell.exe' -Verb RunAs -WindowStyle Hidden -Wait -PassThru `
            -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded
        if ($process.ExitCode -eq 0) { Step 'firewall rule added'; return $true }
        Warn 'The firewall rule could not be added.'
    } catch {
        Warn 'No firewall rule was added (permission was not given).'
    }
    return $false
}

# Asks the router to forward the port to this PC (UPnP), the way games and
# consoles do. Returns: opened, already, taken, unavailable or failed.
function Open-RouterPort([int]$Port, [string]$LanAddress) {
    if (-not (Test-IsWindows) -or -not $LanAddress) { return 'unavailable' }
    try {
        $nat = New-Object -ComObject HNetCfg.NATUPnP
        $mappings = $nat.StaticPortMappingCollection
        if ($null -eq $mappings) { return 'unavailable' }
        $existing = $null
        try { $existing = $mappings.Item($Port, 'UDP') } catch { $existing = $null }
        if ($null -ne $existing) {
            $description = ''
            try { $description = [string]$existing.Description } catch { $description = '' }
            if ($description -eq 'Black Mesa co-op') {
                # Ours, left on the router by an earlier run whose window was closed (or
                # whose PC was shut down) before the server stopped. Replace it, so that
                # it points at this PC's present address and is removed at stop.
                $null = $mappings.Remove($Port, 'UDP')
            } elseif ($existing.InternalClient -eq $LanAddress -and $existing.InternalPort -eq $Port) {
                return 'already'
            } else {
                $script:PortTakenBy = [string]$existing.InternalClient
                return 'taken'
            }
        }
        $null = $mappings.Add($Port, 'UDP', $Port, $LanAddress, $true, 'Black Mesa co-op')
        return 'opened'
    } catch {
        return 'failed'
    }
}

function Close-RouterPort([int]$Port) {
    if (-not (Test-IsWindows)) { return }
    try {
        $nat = New-Object -ComObject HNetCfg.NATUPnP
        $mappings = $nat.StaticPortMappingCollection
        if ($null -ne $mappings) { $mappings.Remove($Port, 'UDP') }
    } catch {
    }
}

# --- starting ------------------------------------------------------------------------

function Get-StateFile([string]$DataDir) { return (Join-Path (Join-Path $DataDir 'state') 'bm.map') }

function Get-StartMap([string]$DataDir, [string]$Requested, [bool]$FromStart) {
    if ($Requested) {
        if ($Requested -notmatch '^[A-Za-z0-9_]{1,64}$') { throw "'$Requested' is not a map name." }
        return $Requested
    }
    if ($FromStart) { return $script:FirstMap }
    $state = Get-StateFile $DataDir
    if (Test-Path -LiteralPath $state) {
        $saved = ([System.IO.File]::ReadAllText($state)).Trim()
        if ($saved -match '^[A-Za-z0-9_]{1,64}$') { return $saved }
    }
    return $script:FirstMap
}

# SourceMod writes a line to its log at every map change. The newest one is the
# map being played, which is where the next start picks the campaign up.
function Get-LastMapChange([string]$ServerDir) {
    $logs = Join-Path (Join-Path (Join-Path (Join-Path $ServerDir 'bms') 'addons') 'sourcemod') 'logs'
    if (-not (Test-Path -LiteralPath $logs)) { return '' }
    $files = @(Get-ChildItem -LiteralPath $logs -Filter 'L*.log' -File | Sort-Object -Property LastWriteTimeUtc -Descending | Select-Object -First 3)
    foreach ($file in $files) {
        $found = [regex]::Matches((Read-SharedText $file.FullName), '(?m)^.*-------- Mapchange to (\S+) --------')
        if ($found.Count -gt 0) { return $found[$found.Count - 1].Value }
    }
    return ''
}

# SourceCoop adds two helper bots for its kill feed, so two slots are added on
# top of the number of people. -nomaster keeps the server out of Steam's public
# server list and makes it ignore server-browser queries; people join by address.
# There is deliberately no -strictportbind (the Linux launcher has it): besides
# its own port the server opens a second one, 27005, which the game also uses.
# With -strictportbind the server stops at once if the game is already running
# on this PC; without it the server just takes the next free number. The port
# that matters is checked to be free before the server is started.
function Get-LaunchArguments($Settings, [string]$StartMap) {
    $list = @('-console', '-game', 'bms', '-ip', '0.0.0.0', '-port', $Settings['PORT'], '-nohltv')
    if ($Settings['PUBLIC_LISTING'] -ne 'on') { $list += '-nomaster' }
    $list += @('-maxplayers', [string]([int]$Settings['MAX_PLAYERS'] + 2), '-condebug',
               '+mp_teamplay', '1', '+exec', 'bmcoop.cfg', '+map', $StartMap)
    return $list
}

function Get-ServerProcess([string]$Srcds) {
    foreach ($process in @(Get-Process -Name 'srcds' -ErrorAction SilentlyContinue)) {
        $path = ''
        try { $path = $process.Path } catch { $path = '' }
        if ($path -and ($path -eq $Srcds)) { return $process }
    }
    return $null
}

function Get-PublicAddress([string]$ServerDir) {
    $log = Join-Path (Join-Path $ServerDir 'bms') 'console.log'
    $found = [regex]::Matches((Read-SharedText $log), 'Public IP is (\d{1,3}(?:\.\d{1,3}){3})')
    if ($found.Count -gt 0) { return $found[$found.Count - 1].Groups[1].Value }
    return ''
}

function Show-JoinInfo($Settings, [string]$ServerDir, [string]$RouterState) {
    $port = $Settings['PORT']
    $lan = Get-LanAddress
    if (-not $lan) { $lan = '<this PC''s address on your home network>' }
    $public = Get-PublicAddress $ServerDir
    $publicKnown = [bool]$public
    if (-not $publicKnown) { $public = '<your public IP address>' }
    Say ''
    Say '  To join, open the game console (the ~ key) and enter:'
    Say ''
    Say '  You, on this PC (and anyone else in your house):'
    Say "      password $($Settings['SERVER_PASSWORD'])"
    Say "      connect ${lan}:$port"
    Say ''
    Say '  Your friends, over the internet:'
    Say "      password $($Settings['SERVER_PASSWORD'])"
    Say "      connect ${public}:$port"
    if (-not $publicKnown) {
        Say '      (to find your public IP address, search the web for "what is my ip" on this PC)'
    }
    Say ''
    switch ($RouterState) {
        'opened'  { Say "  Router: UDP port $port was opened automatically for as long as the server runs." }
        'already' { Say "  Router: UDP port $port is already forwarded to this PC." }
        'taken'   { Warn "Router: UDP port $port is already forwarded to another device ($($script:PortTakenBy)). Friends cannot reach this PC until that is changed on the router." }
        'off'     { Say "  Router: forward UDP port $port to $lan on your router, or friends cannot reach you." }
        'info'    { Say "  Router: friends reach this PC on UDP port $port. The window that started the server says whether the router was set up automatically." }
        default   { Warn "Router: the port could not be opened automatically. Forward UDP port $port to $lan on your router (UDP only), or friends cannot reach you." }
    }
    Say '  The internet address only works from outside your house. On this PC always use the first one.'
}

function Invoke-Prepare($Settings, [switch]$ForceUpdate) {
    $dataDir = $Settings['DATA_DIR']
    $serverDir = Join-Path $dataDir 'server'
    $client = Resolve-ClientGame $Settings
    foreach ($folder in $dataDir, (Join-Path $dataDir 'run'), (Join-Path $dataDir 'state'), (Join-Path $dataDir 'cache')) {
        New-Item -ItemType Directory -Force -Path $folder | Out-Null
    }
    if ($ForceUpdate) {
        Step 'updating the Black Mesa dedicated server'
        Update-Server $dataDir
    } elseif (-not (Test-ServerInstalled $serverDir)) {
        # Only before the first download: an interrupted one has already taken
        # its space, and SteamCMD carries on from where it stopped.
        if (-not (Test-Path -LiteralPath (Join-Path $serverDir 'steamapps'))) { Assert-FreeSpace $dataDir $script:NeededGB }
        Step 'installing the Black Mesa dedicated server: a download of about 35 GB, so this takes a while'
        Update-Server $dataDir -Validate
    }
    $null = Sync-Maps $client $serverDir
    $pins = Read-KeyValueFile $script:VersionsFile
    if ($ForceUpdate -or -not (Test-AddonsCurrent $serverDir $pins)) { Install-Addons $dataDir $pins }
}

function Invoke-Start($Settings) {
    $dataDir = $Settings['DATA_DIR']
    $serverDir = Join-Path $dataDir 'server'
    $srcds = Join-Path $serverDir 'srcds.exe'
    $port = [int]$Settings['PORT']
    if ($null -ne (Get-ServerProcess $srcds)) {
        throw 'The server is already running: look for its window on the taskbar. To stop it, type quit in that window. To see the connect lines again: Start-Windows-Server.cmd info'
    }
    $null = Get-AdminIds $Settings
    $startMap = Get-StartMap $dataDir $Map ([bool]$Fresh)

    $null = Resolve-ClientGame $Settings    # a missing game is reported before anything is asked
    # The firewall question comes now, while someone is at the PC, not after the
    # long download. The rule names the server program by its path, and Windows
    # is only known to honour such a rule when the file is there. On a first run
    # an empty file holds its place until SteamCMD puts the real program there.
    if (-not (Test-Path -LiteralPath $srcds)) {
        New-Item -ItemType Directory -Force -Path $serverDir | Out-Null
        New-Item -ItemType File -Path $srcds | Out-Null
    }
    $firewallReady = Enable-FirewallRule $srcds
    Invoke-Prepare $Settings
    Write-ServerConfig $serverDir $Settings

    if (-not (Test-UdpPortFree $port)) {
        throw "UDP port $port is in use by another program (another game server, perhaps). Close it, or set a different PORT in windows\config.env, then start the server again."
    }
    $lan = Get-LanAddress
    $router = 'off'
    if ($Settings['AUTO_PORT_FORWARD'] -eq 'on') {
        Step 'asking the router to open the port (this can take a few seconds)'
        $router = Open-RouterPort $port $lan
    }

    $log = Join-Path (Join-Path $serverDir 'bms') 'console.log'
    if (Test-Path -LiteralPath $log) { Move-Item -LiteralPath $log -Destination "$log.previous" -Force }
    # A map named with -Map is not remembered until the server reports a level
    # change, so a mistyped name cannot become the map every later start loads.
    if (-not $Map) { Write-TextFile (Get-StateFile $dataDir) @($startMap) }
    $seen = Get-LastMapChange $serverDir

    if (-not $firewallReady) {
        Say ''
        Say '  If Windows now asks whether to let the server (srcds) through the firewall, choose Allow'
        Say '  (on Windows 10: tick both boxes, then Allow access). Do not press Cancel: Windows would'
        Say '  then block the server for your friends.'
    }
    Step "starting the server on map $startMap"
    $process = Start-Process -FilePath $srcds -ArgumentList (Get-LaunchArguments $Settings $startMap) -WorkingDirectory $serverDir -PassThru
    try {
        # The check goes to this PC's home-network address: the server does not
        # answer on 127.0.0.1.
        if ($lan) {
            $up = $false
            $giveUp = (Get-Date).AddSeconds(180)
            while (-not $up -and (Get-Date) -lt $giveUp) {
                if ($process.HasExited) { throw "The server stopped while starting. Its messages are in $log" }
                if (Test-ServerAnswering $lan $port 1500) { $up = $true } else { Start-Sleep -Seconds 2 }
            }
            if (-not $up) { Warn 'The server has not answered after three minutes. It may still be loading: check its window.' }
            else { Step 'the server is up' }
        } else {
            Warn 'This PC does not seem to be connected to a network, so the server could not be checked.'
        }
        # The line that carries the public address arrives a moment after that.
        for ($waited = 0; $waited -lt 12 -and -not (Get-PublicAddress $serverDir); $waited += 2) { Start-Sleep -Seconds 2 }
        if ((Read-SharedText $log) -match 'Could not establish connection to Steam servers') {
            Warn 'The server could not log in to Steam. Nobody can join until it has: check the internet connection, then start the server again.'
        }
        Show-JoinInfo $Settings $serverDir $router
        Say ''
        Say '  Leave this window open while you play: it remembers the map you reached and'
        Say '  tidies up the router when the server stops.'
        Say '  To stop: type quit in the server window (the other window that opened).'
        Say '  Playing on this PC too? If Steam will not start Black Mesa while the server is'
        Say '  running: stop the server, open the game, leave it at its main menu, start the server again.'

        while (-not $process.HasExited) {
            Start-Sleep -Seconds 10
            $line = Get-LastMapChange $serverDir
            if ($line -and $line -ne $seen) {
                $seen = $line
                $m = [regex]::Match($line, 'Mapchange to ([A-Za-z0-9_]{1,64}) ')
                if ($m.Success) { Write-TextFile (Get-StateFile $dataDir) @($m.Groups[1].Value) }
            }
        }
        Say ''
        Step ('server stopped. The next start resumes on ' + (Get-StartMap $dataDir '' $false))
    } finally {
        if ($process.HasExited -and ($router -eq 'opened')) { Close-RouterPort $port }
    }
}

function Show-Help {
    Say 'Black Mesa co-op server for Windows'
    Say ''
    Say '  Start-Windows-Server.cmd                    start the server (installs first if needed)'
    Say '  Start-Windows-Server.cmd start -Fresh       start the campaign from the beginning'
    Say '  Start-Windows-Server.cmd start -Map NAME    start on a given map, e.g. bm_c1a0a'
    Say '  Start-Windows-Server.cmd update             after a game update: update server, maps and add-ons'
    Say '  Start-Windows-Server.cmd info               show the password and the connect lines again'
    Say ''
    Say '  Settings: windows\config.env    Details: README.md'
}

function Invoke-Main {
    if ($Command -eq 'help') { Show-Help; return }
    if (-not (Test-IsWindows)) { throw 'This script is for Windows. On Linux use ./bmcoop (see README.md).' }
    Initialize-Config
    $settings = Get-Settings
    Assert-Settings $settings
    switch ($Command) {
        'start' { Invoke-Start $settings }
        'update' {
            $srcds = Join-Path (Join-Path $settings['DATA_DIR'] 'server') 'srcds.exe'
            if ($null -ne (Get-ServerProcess $srcds)) { throw 'Stop the server first: type quit in its window.' }
            Invoke-Prepare $settings -ForceUpdate
            Step 'update finished. Start the server again when you are ready.'
        }
        'info' { Show-JoinInfo $settings (Join-Path $settings['DATA_DIR'] 'server') 'info' }
    }
}

# Not run when the file is dot-sourced (". .\bmcoop.ps1"), which is how the
# functions above are tested one at a time.
if ($MyInvocation.InvocationName -ne '.') {
    try {
        Invoke-Main
    } catch {
        Write-Host ''
        Write-Host ("[bmcoop] ERROR: " + $_.Exception.Message) -ForegroundColor Red
        exit 1
    }
}
