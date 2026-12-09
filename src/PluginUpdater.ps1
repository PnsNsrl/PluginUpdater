param(
    [switch]$DryRun,
    [switch]$Force,
    [string[]]$Only,
    [switch]$NoModrinth,
    [string]$Proxy,
    [string]$PluginsDir,
    [switch]$NoPause,
    [int]$TimeoutSec = 10,
    [int]$MaxRetries = 3
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
$env:GIT_TERMINAL_PROMPT = '0'
$env:GCM_INTERACTIVE = 'never'

$exePath = $null
try { $exePath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName } catch { }
if ($env:PLUGINUPDATER_HOME -and (Test-Path -LiteralPath $env:PLUGINUPDATER_HOME)) {
    $ScriptDir = $env:PLUGINUPDATER_HOME
} elseif ($exePath -and $exePath.EndsWith('.exe') -and ((Split-Path -Leaf $exePath) -notmatch 'powershell|pwsh')) {
    $ScriptDir = Split-Path -Parent $exePath
} elseif ($PSCommandPath) {
    $ScriptDir = Split-Path -Parent $PSCommandPath
} else {
    $ScriptDir = $PSScriptRoot
}
$ToolDir = $ScriptDir
$RegistryPath = Join-Path $ToolDir 'plugins.registry.json'
if (-not (Test-Path -LiteralPath $RegistryPath)) {
    $ToolDir = Split-Path -Parent $ToolDir
    $RegistryPath = Join-Path $ToolDir 'plugins.registry.json'
}
$SettingsFile = Join-Path $ToolDir 'last_folder.txt'
$LangFile = Join-Path $ToolDir 'lang.txt'
$script:Lang = $null
if (Test-Path -LiteralPath $LangFile) {
    try {
        $lv = (Get-Content -LiteralPath $LangFile -Raw -Encoding UTF8).Trim().ToLowerInvariant()
        if ($lv -eq 'ru' -or $lv -eq 'en') { $script:Lang = $lv }
    } catch { }
}
if (-not $script:Lang) {
    $uiLang = 'en'
    try { $uiLang = [System.Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName.ToLowerInvariant() } catch { }
    if ($uiLang -eq 'ru') { $script:Lang = 'ru' } else { $script:Lang = 'en' }
}

$script:ProxyUrl = $null
foreach ($p in @($Proxy, $env:PROXY, $env:HTTPS_PROXY, $env:HTTP_PROXY)) {
    if ($p -and $p.Trim() -match '^(https?|socks5h?)://') {
        $script:ProxyUrl = $p.Trim()
        break
    }
}

$script:GitNetArgs = @('-c', 'http.lowSpeedLimit=1000', '-c', 'http.lowSpeedTime=60')
if ($script:ProxyUrl) { $script:GitNetArgs += @('-c', "http.proxy=$($script:ProxyUrl)") }

$script:GhReleaseCache = @{}
$ZipReady = $false
try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $ZipReady = $true
} catch { }

try {
    Add-Type -AssemblyName System.Windows.Forms
    $cs = '[DllImport("user32.dll")] public static extern IntPtr GetConsoleWindow(); [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect); [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hWnd, int x, int y, int w, int h, bool repaint); public struct RECT { public int Left, Top, Right, Bottom; } public struct COORD { public short X, Y; } [DllImport("kernel32.dll")] public static extern IntPtr GetStdHandle(int nStdHandle); [DllImport("kernel32.dll")] public static extern bool SetConsoleScreenBufferSize(IntPtr hConsoleOutput, COORD dwSize);'
    Add-Type -Name Win32 -Namespace Native -MemberDefinition $cs
    if (-not [Console]::IsOutputRedirected) {
        try {
            $cs2 = '[StructLayout(LayoutKind.Sequential)] public struct CONSOLE_FONT_INFO_EX { public uint cbSize; public uint nFont; public short dwFontSizeX; public short dwFontSizeY; public int FontFamily; public int FontWeight; [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string FaceName; } [DllImport("kernel32.dll", SetLastError=true)] public static extern bool SetCurrentConsoleFontEx(IntPtr hOut, bool bMax, ref CONSOLE_FONT_INFO_EX lp); [DllImport("kernel32.dll")] public static extern IntPtr GetStdHandle(int nStdHandle);'
            Add-Type -Name Font -Namespace Native -MemberDefinition $cs2
            $fi = New-Object Native.Font+CONSOLE_FONT_INFO_EX
            $fi.FaceName = 'Consolas'
            $fi.cbSize = [uint32][System.Runtime.InteropServices.Marshal]::SizeOf($fi)
            $fi.dwFontSizeX = 14
            $fi.dwFontSizeY = 28
            $fi.FontFamily = 54
            $fi.FontWeight = 700
            $hOut = [Native.Font]::GetStdHandle(-11)
            [void][Native.Font]::SetCurrentConsoleFontEx($hOut, $false, [ref]$fi)
            Start-Sleep -Milliseconds 200
        } catch { }
        try { & mode.com con cols=110 lines=36 | Out-Null } catch { }
        try {
            $buf = New-Object Native.Win32+COORD
            $buf.X = 110
            $buf.Y = 3000
            [void][Native.Win32]::SetConsoleScreenBufferSize([Native.Win32]::GetStdHandle(-11), $buf)
        } catch { }
        Start-Sleep -Milliseconds 200
    }
    $hWnd = [Native.Win32]::GetConsoleWindow()
    if ($hWnd -ne [IntPtr]::Zero) {
        $b = New-Object Native.Win32+RECT
        [void][Native.Win32]::GetWindowRect($hWnd, [ref]$b)
        $sw = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width
        $sh = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Height
        [void][Native.Win32]::MoveWindow($hWnd, [int](($sw - ($b.Right - $b.Left) - 40) / 2), [int](($sh - ($b.Bottom - $b.Top) - 40) / 2), ($b.Right - $b.Left + 40), ($b.Bottom - $b.Top + 20), $true)
    }
} catch { }

if (-not [Console]::IsOutputRedirected) { try { Clear-Host } catch { } }
try { $Host.UI.RawUI.WindowTitle = 'PluginUpdater' } catch { }
try {
    Add-Type -Name Title -Namespace Native -MemberDefinition '[DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] public static extern bool SetConsoleTitleW(string lpConsoleTitle);'
    [void][Native.Title]::SetConsoleTitleW('PluginUpdater')
} catch { }
try {
    Add-Type -Name Codepage -Namespace Native -MemberDefinition '[DllImport("kernel32.dll")] public static extern bool SetConsoleOutputCP(uint codePage); [DllImport("kernel32.dll")] public static extern bool SetConsoleCP(uint codePage);'
    [void][Native.Codepage]::SetConsoleOutputCP(65001)
    [void][Native.Codepage]::SetConsoleCP(65001)
} catch { }
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

function Write-Bad([string]$Text) { Write-Host $Text -ForegroundColor Red }

function T([string]$Ru, [string]$En) {
    if ($script:Lang -eq 'en') { return $En }
    return $Ru
}

function Write-Thanks {
    Write-Host ''
    Write-Host (T '  Спасибо за использование моего скрипта! По желанию подпишитесь на ТГК: pnsnsrl.' '  Thanks for using my script! Feel free to subscribe to my Telegram channel: pnsnsrl.') -ForegroundColor Magenta
}

function Exit-App([int]$Code) {
    if (-not $NoPause) {
        Write-Host ''
        try { [void](Read-Host '  Нажмите Enter для выхода') } catch { }
    }
    exit $Code
}

function Get-NormalizedName([string]$Name) {
    if (-not $Name) { return '' }
    return ($Name.ToLowerInvariant() -replace '[^a-z0-9]', '')
}

function ConvertTo-VersionCore([string]$Raw) {
    if (-not $Raw) { return '' }
    $v = $Raw.Trim().Trim('"').Trim("'")
    $v = $v -replace '^\s*[vV](?=\d)', ''
    $v = $v -replace '^(?i)(paper|purpur|spigot|bukkit|fabric|forge|neoforge|velocity|bungee|bungeecord|waterfall)[-_]', ''
    $v = $v -replace '\+.*$', ''
    $v = $v -replace '(?i)-(paper|purpur|spigot|bukkit|fabric|forge|neoforge|velocity|bungee|bungeecord|waterfall)(-.*)?$', ''
    $v = $v -replace '^(?i)(release|stable|build)[-_]', ''
    $m = [regex]::Match($v, '\d+(?:\.\d+)*(?:[-+._][A-Za-z0-9][A-Za-z0-9._\-]*)?')
    if ($m.Success) { return $m.Value }
    return $v.Trim()
}

function Test-Prerelease([string]$Version) {
    if (-not $Version) { return $false }
    return ($Version -match '(?i)(^|[.\-_+])(alpha|beta|snapshot|rc|pre|preview|dev)[.\-_]?\d*')
}

function Compare-Versions([string]$A, [string]$B) {
    $va = ConvertTo-VersionCore $A
    $vb = ConvertTo-VersionCore $B
    if (-not $va -and -not $vb) { return 0 }
    if (-not $va) { return -1 }
    if (-not $vb) { return 1 }
    $ta = @([regex]::Matches($va, '\d+|[A-Za-z]+') | ForEach-Object { $_.Value })
    $tb = @([regex]::Matches($vb, '\d+|[A-Za-z]+') | ForEach-Object { $_.Value })
    $len = [Math]::Max($ta.Count, $tb.Count)
    for ($i = 0; $i -lt $len; $i++) {
        $x = if ($i -lt $ta.Count) { $ta[$i] } else { '0' }
        $y = if ($i -lt $tb.Count) { $tb[$i] } else { '0' }
        $xn = [long]0
        $yn = [long]0
        $xNum = [long]::TryParse($x, [ref]$xn)
        $yNum = [long]::TryParse($y, [ref]$yn)
        if ($xNum -and $yNum) {
            if ($xn -lt $yn) { return -1 }
            if ($xn -gt $yn) { return 1 }
        } else {
            $c = [string]::Compare($x, $y, [StringComparison]::OrdinalIgnoreCase)
            if ($c -lt 0) { return -1 }
            if ($c -gt 0) { return 1 }
        }
    }
    return 0
}

function Get-JarPluginInfo([string]$Path) {
    if (-not $ZipReady) { return $null }
    $zip = $null
    try {
        $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
        $entry = $zip.Entries | Where-Object { $_.FullName -eq 'plugin.yml' } | Select-Object -First 1
        if (-not $entry) {
            $entry = $zip.Entries | Where-Object { $_.FullName -eq 'paper-plugin.yml' } | Select-Object -First 1
        }
        if (-not $entry) { return $null }
        $reader = New-Object System.IO.StreamReader($entry.Open())
        $text = $reader.ReadToEnd()
        $reader.Close()
        $name = $null
        $version = $null
        foreach ($line in ($text -split "`r?`n")) {
            if (-not $name -and $line -match '^\s*name\s*:\s*(.+?)\s*$') {
                $name = $Matches[1].Trim().Trim('"').Trim("'")
            } elseif (-not $version -and $line -match '^\s*version\s*:\s*(.+?)\s*$') {
                $version = $Matches[1].Trim().Trim('"').Trim("'")
            }
        }
        if ($version -match '^\$\{.*\}$') { $version = $null }
        if ($name -eq '') { $name = $null }
        return [pscustomobject]@{ Name = $name; Version = $version }
    } catch {
        return $null
    } finally {
        if ($zip) { $zip.Dispose() }
    }
}

function Invoke-CurlText([string]$Url, [string[]]$Extra) {
    $args = @('-sS', '-L', '--fail', '--connect-timeout', '20', '--max-time', '90', '-H', 'User-Agent: PluginUpdater/1.0', '-H', 'Accept: application/json')
    if ($script:ProxyUrl) { $args += @('--proxy', $script:ProxyUrl) }
    if ($Extra) { $args += $Extra }
    $args += $Url
    $out = & curl.exe @args 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw ("HTTP error $($LASTEXITCODE): " + (($out | Select-Object -First 1) -join ''))
    }
    return ($out -join "`n")
}

function Invoke-CurlFile([string]$Url, [string]$OutFile, [int]$MaxSeconds = 90, [string]$SpeedLimit = '51200') {
    if (Test-Path -LiteralPath $OutFile) { Remove-Item -LiteralPath $OutFile -Force -ErrorAction SilentlyContinue }
    $args = @('-sS', '-L', '--fail', '--connect-timeout', [string]$TimeoutSec, '--speed-limit', $SpeedLimit, '--speed-time', [string]$TimeoutSec, '--max-time', [string]$MaxSeconds, '-H', 'User-Agent: PluginUpdater/1.0', '--write-out', '%{speed_download}', '-o', $OutFile)
    if ($script:ProxyUrl) { $args += @('--proxy', $script:ProxyUrl) }
    $args += $Url
    $out = & curl.exe @args 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw ("curl exit $($LASTEXITCODE): " + (($out | Select-Object -First 1) -join ''))
    }
    if (-not (Test-Path -LiteralPath $OutFile)) { throw 'файл не создан' }
    $speed = [double]0
    $lines = @($out)
    if ($lines.Count -gt 0) {
        $raw = ([string]$lines[$lines.Count - 1]).Trim()
        [void][double]::TryParse($raw, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$speed)
    }
    return $speed
}

function Get-GitHubTags([string]$Repo) {
    $out = & git @script:GitNetArgs ls-remote --tags --refs "https://github.com/$Repo.git" 2>$null
    if ($LASTEXITCODE -ne 0) { throw "git ls-remote exit $LASTEXITCODE" }
    $tags = @()
    foreach ($line in @($out)) {
        if ($line -match '\srefs/tags/(.+)$') { $tags += $Matches[1] }
    }
    return $tags
}

function Get-GitHubReleases([string]$Repo) {
    if ($script:GhReleaseCache.ContainsKey($Repo)) { return $script:GhReleaseCache[$Repo] }
    $json = Invoke-CurlText -Url "https://api.github.com/repos/$Repo/releases?per_page=40"
    $obj = @($json | ConvertFrom-Json)
    if ($obj.Count -eq 1 -and $obj[0] -is [System.Array]) { $obj = @($obj[0]) }
    $script:GhReleaseCache[$Repo] = $obj
    return $obj
}

function Get-GitHubAssetUrl([string]$Repo, [string]$Tag, [string]$Pattern, [string]$Exclude) {
    $releases = Get-GitHubReleases -Repo $Repo
    $rel = @($releases | Where-Object { $_.tag_name -eq $Tag } | Select-Object -First 1)
    if ($rel.Count -eq 0) { return $null }
    $assets = @($rel[0].assets)
    if ($Exclude) { $assets = @($assets | Where-Object { $_.name -notmatch $Exclude }) }
    if ($Pattern) { $assets = @($assets | Where-Object { $_.name -match $Pattern }) }
    $jar = @($assets | Where-Object { $_.name -match '(?i)\.jar$' } | Select-Object -First 1)
    if ($jar.Count -eq 0) { return $null }
    return $jar[0].browser_download_url
}

function Get-ModrinthVersions([string]$Slug, [string]$GameVersion) {
    $base = "https://api.modrinth.com/v2/project/$Slug/version"
    $loaders = [Uri]::EscapeDataString('["paper","purpur","spigot","bukkit"]')
    $urls = @()
    if ($GameVersion) {
        $gv = [Uri]::EscapeDataString(('["' + $GameVersion + '"]'))
        $urls += "$base`?loaders=$loaders&game_versions=$gv"
    }
    $urls += "$base`?loaders=$loaders"
    $urls += $base
    $list = @()
    foreach ($u in $urls) {
        $json = Invoke-CurlText -Url $u
        $list = @($json | ConvertFrom-Json)
        if ($list.Count -eq 1 -and $list[0] -is [System.Array]) { $list = @($list[0]) }
        if ($list.Count -gt 0) { break }
    }
    return $list
}

function Get-SpigotVersion([string]$Url) {
    $ver = $null
    if ($Url -match '(?i)spigotmc\.org') {
        $hist = $Url.TrimEnd('/')
        if ($hist -notmatch '(?i)/history$') { $hist += '/history' }
        try {
            $html = Invoke-CurlText -Url $hist
            $m = [regex]::Match($html, '<td class="version">\s*([^<]+)')
            if ($m.Success) { $ver = $m.Groups[1].Value.Trim() }
        } catch { }
        if (-not $ver) {
            try {
                $html = Invoke-CurlText -Url $Url
                $m = [regex]::Match($html, '"version"\s*:\s*"([^"]+)"')
                if ($m.Success) { $ver = $m.Groups[1].Value.Trim() }
            } catch { }
        }
    } else {
        try {
            $html = Invoke-CurlText -Url $Url
            $m = [regex]::Match($html, '"version"\s*:\s*"([^"]+)"')
            if ($m.Success) { $ver = $m.Groups[1].Value.Trim() }
        } catch { }
    }
    return $ver
}

function Get-RowCompareVersion($Row) {
    $v = $Row.Version
    if (-not $Row.FileName) { return $v }
    $nameKey = Get-NormalizedName $Row.Plugin
    $base = [IO.Path]::GetFileNameWithoutExtension($Row.FileName)
    if (-not $base) { return $v }
    if (-not (Get-NormalizedName $base).StartsWith($nameKey)) { return $v }
    $m = [regex]::Match($base, '\d+(?:\.\d+)*(?:[-+][\w.]+)?')
    if ($m.Success -and (Compare-Versions $m.Value $v) -gt 0) { return $m.Value }
    return $v
}

function Resolve-SpigotCheck($Row) {
    $url = $script:SpigotLinks[$Row.Plugin.ToLowerInvariant()]
    if (-not $url) { return $false }
    $ver = Get-SpigotVersion -Url $url
    if (-not $ver) {
        $Row.Status = 'ERROR'
        $Row.Note = (T 'SpigotMC: страница не разобрана' 'SpigotMC: page could not be parsed')
        return $true
    }
    if ($ver -notmatch '^\d') {
        $Row.Status = 'MANUAL'
        $Row.NewVersion = $ver
        $Row.Note = (T "SpigotMC: $ver (проверьте вручную)" "SpigotMC: $ver (check manually)")
        return $true
    }
    $localV = Get-RowCompareVersion $Row
    if ((Compare-Versions $ver $localV) -gt 0) {
        $Row.Status = 'MANUAL'
        $Row.NewVersion = $ver
        $Row.Note = (T "SpigotMC: $ver — скачать вручную" "SpigotMC: $ver — download manually")
        return $true
    }
    $Row.Status = 'OK'
    return $true
}

function Resolve-PluginUpdate {
    param($Entry, [string]$LocalVersion, [string]$GameVersion, $Row)

    $gh = $null
    $mr = $null
    $ghErr = $null
    $mrErr = $null

    if (-not $Entry.github -and -not $Entry.modrinth -and -not $Entry.rawJar) {
        if (Resolve-SpigotCheck $Row) { return }
        $Row.Status = 'SKIP'
        $Row.Note = (T 'нет источника' 'no source')
        return
    }

    if ($Entry.github) {
        try {
            $tags = Get-GitHubTags -Repo $Entry.github
            $best = $null
            foreach ($t in @($tags)) {
                if ($t -notmatch '\d') { continue }
                $clean = ConvertTo-VersionCore $t
                if (-not $clean) { continue }
                if ((Test-Prerelease $clean) -and -not (Test-Prerelease $LocalVersion)) { continue }
                if (-not $best -or (Compare-Versions $clean $best.Clean) -gt 0) {
                    $best = [pscustomobject]@{ Tag = $t; Clean = $clean }
                }
            }
            if ($best) {
                if ((Compare-Versions $best.Clean $LocalVersion) -gt 0) {
                    $url = Get-GitHubAssetUrl -Repo $Entry.github -Tag $best.Tag -Pattern $Entry.asset -Exclude $Entry.assetExclude
                    if ($url) {
                        $gh = [pscustomobject]@{ Version = $best.Clean; Url = $url; Source = 'GitHub'; Raw = $best.Tag }
                    } else {
                        $ghErr = (T 'нет jar в релизе' 'no jar in release')
                    }
                }
            } else {
                if (@($tags).Count -eq 0) { $ghErr = (T 'нет тегов' 'no tags') }
            }
        } catch {
            $ghErr = $_.Exception.Message
        }
    }

    if ($Entry.modrinth -and -not $NoModrinth) {
        try {
            $versions = Get-ModrinthVersions -Slug $Entry.modrinth -GameVersion $GameVersion
            $best = $null
            foreach ($v in @($versions)) {
                $files = @($v.files)
                if ($files.Count -eq 0) { continue }
                $file = @($files | Where-Object { $_.primary } | Select-Object -First 1)
                if ($file.Count -eq 0) { $file = @($files[0]) }
                $clean = ConvertTo-VersionCore $v.version_number
                if (-not $clean) { continue }
                if ((Test-Prerelease $clean) -and -not (Test-Prerelease $LocalVersion)) { continue }
                if (-not $best -or (Compare-Versions $clean $best.Clean) -gt 0) {
                    $best = [pscustomobject]@{ Clean = $clean; Url = $file[0].url; Raw = $v.version_number }
                }
            }
            if ($best) {
                $mr = [pscustomobject]@{ Version = $best.Clean; Url = $best.Url; Source = 'Modrinth'; Raw = $best.Raw }
            } elseif (@($versions).Count -eq 0) {
                $mrErr = (T 'нет версий' 'no versions')
            }
        } catch {
            $mrErr = $_.Exception.Message
        }
    }

    $raw = $null
    $rawErr = $null
    if ($Entry.rawJar) {
        $tmpRaw = Join-Path $env:TEMP ('PluginUpdater_raw_' + [Guid]::NewGuid().ToString('N') + '.jar')
        try {
            [void](Invoke-CurlFile -Url $Entry.rawJar -OutFile $tmpRaw -MaxSeconds 45 -SpeedLimit '25600')
            $info = Get-JarPluginInfo $tmpRaw
            if ($info -and $info.Version) {
                $raw = [pscustomobject]@{ Version = (ConvertTo-VersionCore $info.Version); Url = $Entry.rawJar; Source = 'GitHub raw'; Raw = $info.Version }
            } else {
                $rawErr = (T 'в jar нет версии' 'no version in jar')
            }
        } catch {
            $rawErr = $_.Exception.Message
        } finally {
            if (Test-Path -LiteralPath $tmpRaw) { Remove-Item -LiteralPath $tmpRaw -Force -ErrorAction SilentlyContinue }
        }
    }

    $cand = $null
    foreach ($c in @($gh, $mr, $raw)) {
        if (-not $c) { continue }
        if (-not $cand -or (Compare-Versions $c.Version $cand.Version) -gt 0) { $cand = $c }
    }

    if (-not $cand) {
        if (Resolve-SpigotCheck $Row) { return }
        if ($ghErr -and $mrErr) {
            $Row.Status = 'ERROR'
            $Row.Note = (T 'источники недоступны' 'sources unavailable')
        } elseif ($rawErr -and -not $Entry.github -and -not $Entry.modrinth) {
            $Row.Status = 'ERROR'
            $Row.Note = 'github raw: ' + $rawErr
        } elseif ($ghErr -and -not $Entry.modrinth) {
            $Row.Status = 'ERROR'
            $Row.Note = 'github: ' + $ghErr
        } elseif ($mrErr -and -not $Entry.github) {
            $Row.Status = 'ERROR'
            $Row.Note = 'modrinth: ' + $mrErr
        } else {            $Row.Status = 'OK'
        }
        return
    }

    if ((Compare-Versions $cand.Version $LocalVersion) -le 0) {
        $Row.Status = 'OK'
        return
    }

    $Row.Status = 'UPDATE'
    $Row.NewVersion = $cand.Version
    $Row.Source = $cand.Source
    $Row.Note = $cand.Source

    $list = New-Object 'System.Collections.Generic.List[string]'
    if ($cand.Source -eq 'GitHub') {
        [void]$list.Add($cand.Url)
        foreach ($m in @($script:GithubMirrors)) {
            if ($m) { [void]$list.Add($m.TrimEnd('/') + '/' + $cand.Url) }
        }
    } else {
        [void]$list.Add($cand.Url)
    }
    if ($mr -and (Compare-Versions $mr.Version $cand.Version) -eq 0 -and -not $list.Contains($mr.Url)) {
        [void]$list.Add($mr.Url)
    }
    if ($raw -and (Compare-Versions $raw.Version $cand.Version) -eq 0 -and -not $list.Contains($raw.Url)) {
        [void]$list.Add($raw.Url)
    }
    if ($gh -and (Compare-Versions $gh.Version $cand.Version) -eq 0) {
        if (-not $list.Contains($gh.Url)) { [void]$list.Add($gh.Url) }
        foreach ($m in @($script:GithubMirrors)) {
            if ($m) {
                $mu = $m.TrimEnd('/') + '/' + $gh.Url
                if (-not $list.Contains($mu)) { [void]$list.Add($mu) }
            }
        }
    }
    $Row.Urls = @($list)
    $Row.Url = $Row.Urls[0]
}

function Get-OwnPluginSet($OwnDirs, $Fallback) {
    $set = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($n in @($Fallback)) {
        $k = Get-NormalizedName $n
        if ($k) { [void]$set.Add($k) }
    }
    foreach ($d in @($OwnDirs)) {
        if (-not $d) { continue }
        $expanded = $d
        if ($expanded -match '^%([^%]+)%') {
            $var = $Matches[1]
            $val = [Environment]::GetEnvironmentVariable($var)
            if ($val) { $expanded = $expanded -replace '%[^%]+%', $val }
        }
        if (-not (Test-Path -LiteralPath $expanded)) { continue }
        foreach ($sub in @(Get-ChildItem -LiteralPath $expanded -Directory -ErrorAction SilentlyContinue)) {
            $k = Get-NormalizedName $sub.Name
            if ($k) { [void]$set.Add($k) }
        }
    }
    return ,$set
}

function Test-OwnPlugin($Name, $Set) {
    $n = Get-NormalizedName $Name
    if (-not $n) { return $false }
    if ($Set.Contains($n)) { return $true }
    foreach ($o in $Set) {
        $b = $o -replace '(?i)(fabric|neoforge|forge|paper|spigot|bukkit|plugin|build|dev|main|test|release)$', ''
        $b = $b -replace '\d+$', ''
        if ($b -eq $n) { return $true }
    }
    return $false
}

function Initialize-BackupRepo {
    if (-not (Test-Path -LiteralPath $BackupDir)) {
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    }
    if (-not (Test-Path -LiteralPath (Join-Path $BackupDir '.git'))) {
        $out = & git @script:GitNetArgs init -q $BackupDir 2>&1
        if ($LASTEXITCODE -ne 0) { throw ('git init: ' + (($out | Select-Object -First 1) -join '')) }
        & git -C $BackupDir symbolic-ref HEAD refs/heads/main 2>$null | Out-Null
    }
    $uname = & git -C $BackupDir config user.name 2>$null
    if (-not $uname) {
        & git -C $BackupDir config user.name 'PluginUpdater' | Out-Null
        & git -C $BackupDir config user.email 'pluginupdater@localhost' | Out-Null
    }
    $ignore = Join-Path $BackupDir '.gitignore'
    if (-not (Test-Path -LiteralPath $ignore)) {
        [IO.File]::WriteAllText($ignore, "logs/`r`n", (New-Object System.Text.UTF8Encoding $false))
    }
    if (-not (Test-Path -LiteralPath $LogDir)) {
        New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
    }
}

function Save-OldJar([string]$JarPath, [string]$PluginName, [string]$OldVersion, [string]$NewVersion) {
    $safe = ($PluginName -replace '[^\w\.\-]', '_')
    if (-not (Test-Path -LiteralPath $BackupDir)) {
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    }
    $dest = Join-Path $BackupDir (Split-Path -Leaf $JarPath)
    Copy-Item -LiteralPath $JarPath -Destination $dest -Force

    & git -C $BackupDir add -A 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'git add failed' }
    $pending = @(& git -C $BackupDir status --porcelain 2>$null)
    if ($pending.Count -gt 0) {
        $msg = "Update {0}: {1} -> {2}" -f $PluginName, $OldVersion, $NewVersion
        $out = & git @script:GitNetArgs -C $BackupDir commit -m $msg 2>&1
        if ($LASTEXITCODE -ne 0) { throw ('git commit: ' + (($out | Select-Object -First 1) -join '')) }
    }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $tag = "upd-$safe-$stamp"
    $suffix = 1
    while ($true) {
        & git -C $BackupDir rev-parse -q --verify "refs/tags/$tag" 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { break }
        $tag = "upd-$safe-$stamp-$suffix"
        $suffix++
    }
    $out = & git -C $BackupDir tag $tag 2>&1
    if ($LASTEXITCODE -ne 0) { throw ('git tag: ' + (($out | Select-Object -First 1) -join '')) }
    return [pscustomobject]@{ Path = $dest; Tag = $tag }
}

function Test-DownloadedJar([string]$Path, [string]$ExpectedName) {
    if (-not (Test-Path -LiteralPath $Path)) { throw (T 'файл не скачан' 'file was not downloaded') }
    $size = (Get-Item -LiteralPath $Path).Length
    if ($size -lt 8000) { throw ((T 'файл слишком мал ({0} байт)' 'file is too small ({0} bytes)') -f $size) }
    $info = Get-JarPluginInfo $Path
    if (-not $info -or -not $info.Name) { throw (T 'в jar нет plugin.yml' 'no plugin.yml in jar') }
    if ($ExpectedName -and $info.Name -ine $ExpectedName) {
        throw ((T 'имя внутри jar: {0}, ожидалось {1}' 'name inside jar: {0}, expected {1}') -f $info.Name, $ExpectedName)
    }
    if (-not $info.Version) { throw (T 'в plugin.yml нет version' 'no version in plugin.yml') }
    return $info
}

function Get-StoredFolders {
    if (-not (Test-Path -LiteralPath $SettingsFile)) { return @() }
    try {
        return @(Get-Content -LiteralPath $SettingsFile -Encoding UTF8 -ErrorAction SilentlyContinue |
            ForEach-Object { $_.Trim().Trim('"') } |
            Where-Object { $_ })
    } catch {
        return @()
    }
}

function Save-StoredFolders($Paths) {
    $uniq = New-Object 'System.Collections.Generic.List[string]'
    foreach ($p in @($Paths)) {
        if (-not $p) { continue }
        $p = $p.Trim().Trim('"').TrimEnd('\')
        if (-not $p) { continue }
        $exists = $false
        foreach ($u in $uniq) { if ($u -ieq $p) { $exists = $true; break } }
        if (-not $exists) { [void]$uniq.Add($p) }
    }
    $text = ''
    if ($uniq.Count -gt 0) { $text = ($uniq -join "`r`n") + "`r`n" }
    [IO.File]::WriteAllText($SettingsFile, $text, (New-Object System.Text.UTF8Encoding $false))
}

function Add-StoredFolder([string]$Path) {
    $list = @(Get-StoredFolders)
    $list += $Path
    Save-StoredFolders $list
}

function Select-PluginsFolderDialog {
    $stored = @(Get-StoredFolders)
    $initial = $null
    if ($stored.Count -gt 0) { $initial = $stored[$stored.Count - 1] }
    while ($true) {
        $picked = $null
        try {
            $shell = New-Object -ComObject Shell.Application
            $start = 0
            if ($initial -and (Test-Path -LiteralPath $initial)) { $start = $initial }
            $folder = $shell.BrowseForFolder(0, 'Выделите папку плагинов выбранного сервера (папка plugins)', 0, $start)
            if ($folder) { $picked = $folder.Self.Path }
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
        } catch {
            Add-Type -AssemblyName System.Windows.Forms | Out-Null
            $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
            $dlg.Description = 'Выделите папку плагинов выбранного сервера (папка plugins)'
            $dlg.ShowNewFolderButton = $false
            if ($initial -and (Test-Path -LiteralPath $initial)) { $dlg.SelectedPath = $initial }
            $res = $dlg.ShowDialog()
            if ($res -eq [System.Windows.Forms.DialogResult]::OK) { $picked = $dlg.SelectedPath }
        }
        if (-not $picked) { return $null }
        $picked = $picked.TrimEnd('\')
        if ([IO.Path]::GetFileName($picked) -ine 'plugins') {
            try { [void][System.Windows.Forms.MessageBox]::Show('Выберите именно папку plugins (например: D:\server\plugins).', 'PluginUpdater', 'OK', 'Warning') } catch { }
            $initial = Split-Path -Parent $picked
            continue
        }
        return $picked
    }
}

function Select-PluginsFolder {
    $paths = @(Get-StoredFolders)
    if ($paths.Count -eq 0) {
        $picked = Select-PluginsFolderDialog
        if ($picked) { Add-StoredFolder $picked }
        return $picked
    }
    while ($true) {
        Write-Host ''
        Write-Host (T '  --- ВЫБОР ПАПКИ ПЛАГИНОВ ---' '  --- SELECT PLUGINS FOLDER ---') -ForegroundColor Cyan
        for ($i = 0; $i -lt $paths.Count; $i++) {
            $ok = Test-Path -LiteralPath $paths[$i]
            if ($ok) {
                Write-Host ("  {0}. {1}" -f ($i + 1), $paths[$i]) -ForegroundColor White
            } else {
                Write-Host ("  {0}. {1}{2}" -f ($i + 1), $paths[$i], (T '  (не найдена)' '  (not found)')) -ForegroundColor DarkGray
            }
        }
        Write-Host (T '  0. выбрать через окно' '  0. browse with a dialog') -ForegroundColor DarkGray
        Write-Host (T '  L. сменить язык (ru/en)' '  L. change language (ru/en)') -ForegroundColor DarkGray
        Write-Host (T '  Введите номер, либо вставьте путь к новой папке plugins:' '  Enter a number, or paste a path to a new plugins folder:') -ForegroundColor Cyan
        $ans = ''
        try { $ans = (Read-Host '  >').Trim() } catch { $ans = '' }
        if (-not $ans) { continue }

        if ($ans -eq '0') {
            $picked = Select-PluginsFolderDialog
            if ($picked) {
                Add-StoredFolder $picked
                return $picked
            }
            continue
        }

        if ($ans -ieq 'l' -or $ans -ieq 'lang' -or $ans -ieq '/lang') {
            Write-Host (T '  1 - English    2 - Русский' '  1 - English    2 - Russian') -ForegroundColor Cyan
            $pick = ''
            try { $pick = (Read-Host '  >').Trim() } catch { $pick = '' }
            if ($pick -eq '1') { $script:Lang = 'en' }
            elseif ($pick -eq '2') { $script:Lang = 'ru' }
            else { continue }
            [IO.File]::WriteAllText($LangFile, $script:Lang, (New-Object System.Text.UTF8Encoding $false))
            continue
        }

        $num = 0
        if ([int]::TryParse($ans, [ref]$num)) {
            if ($num -ge 1 -and $num -le $paths.Count) {
                $sel = $paths[$num - 1].TrimEnd('\')
                if (-not (Test-Path -LiteralPath $sel)) {
                    Write-Bad (T '  Папка не найдена.' '  Folder not found.')
                    continue
                }
                if ([IO.Path]::GetFileName($sel) -ine 'plugins') {
                    Write-Bad (T '  Нужна именно папка plugins.' '  The folder must be named plugins.')
                    continue
                }
                return $sel
            }
            Write-Bad (T '  Нет такого номера.' '  No such number.')
            continue
        }

        $p = $ans.Trim().Trim('"')
        if (-not (Test-Path -LiteralPath $p)) {
            Write-Bad (T '  Путь не найден.' '  Path not found.')
            continue
        }
        $p = (Resolve-Path -LiteralPath $p).Path.TrimEnd('\')
        if ([IO.Path]::GetFileName($p) -ine 'plugins') {
            Write-Bad (T '  Нужна именно папка plugins.' '  The folder must be named plugins.')
            continue
        }
        Add-StoredFolder $p
        return $p
    }
}

if (-not (Test-Path -LiteralPath $RegistryPath)) {
    Write-Bad ((T 'Не найден registry: ' 'Registry not found: ') + $RegistryPath)
    Exit-App 1
}
if (-not (Get-Command git.exe -ErrorAction SilentlyContinue)) {
    Write-Bad (T 'git.exe не найден в PATH' 'git.exe not found in PATH')
    Exit-App 1
}
if (-not (Get-Command curl.exe -ErrorAction SilentlyContinue)) {
    Write-Bad (T 'curl.exe не найден в PATH' 'curl.exe not found in PATH')
    Exit-App 1
}

if ($PluginsDir) {
    $PluginsDir = $PluginsDir.Trim().Trim('"')
    if (-not (Test-Path -LiteralPath $PluginsDir)) {
        Write-Bad ((T 'Не найдена папка плагинов: ' 'Plugins folder not found: ') + $PluginsDir)
        Exit-App 1
    }
    $PluginsDir = (Resolve-Path -LiteralPath $PluginsDir).Path
} else {
    $PluginsDir = Select-PluginsFolder
}
if (-not $PluginsDir) {
    Write-Host ''
    Write-Host (T '  Папка не выбрана. Выход.' '  No folder selected. Exiting.') -ForegroundColor Yellow
    Write-Host ''
    Exit-App 0
}
$PluginsDir = $PluginsDir.TrimEnd('\')
if ([IO.Path]::GetFileName($PluginsDir) -ine 'plugins') {
    Write-Bad (T 'Выбранная папка должна называться plugins.' 'The selected folder must be named plugins.')
    Exit-App 1
}
$BaseDir = Split-Path -Parent $PluginsDir
$BackupDir = Join-Path $ToolDir '.old_plugins'
$LogDir = Join-Path $BackupDir 'logs'

$registry = Get-Content -LiteralPath $RegistryPath -Raw -Encoding UTF8 | ConvertFrom-Json
$script:GithubMirrors = @($registry.githubMirrors | Where-Object { $_ })
$ownSet = Get-OwnPluginSet -OwnDirs $registry.ownDirs
foreach ($h in @($registry.hide)) {
    $hk = Get-NormalizedName $h
    if ($hk) { [void]$ownSet.Add($hk) }
}

$script:SpigotLinks = @{}
$spigotLinksPath = Join-Path $ToolDir 'spigot-links.json'
if (Test-Path -LiteralPath $spigotLinksPath) {
    try {
        $links = Get-Content -LiteralPath $spigotLinksPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($prop in $links.PSObject.Properties) {
            if ($prop.Value) { $script:SpigotLinks[$prop.Name.ToLowerInvariant()] = [string]$prop.Value }
        }
    } catch { }
}

$gameVersion = $null
$versionsDir = Join-Path $BaseDir 'versions'
if (Test-Path -LiteralPath $versionsDir) {
    $vd = @(Get-ChildItem -LiteralPath $versionsDir -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
    if ($vd.Count -gt 0) { $gameVersion = $vd[0].Name }
}

Initialize-BackupRepo
$LogFile = Join-Path $LogDir 'PluginUpdater_log.txt'
try {
    if ((Get-Item -LiteralPath $LogFile -ErrorAction SilentlyContinue).Length -gt 1MB) {
        Remove-Item -LiteralPath $LogFile -Force -ErrorAction SilentlyContinue
    }
} catch { }
try { Start-Transcript -Path $LogFile -Append | Out-Null } catch { }

Write-Host ''
Write-Host '  ==================================================' -ForegroundColor DarkCyan
Write-Host '                    PluginUpdater' -ForegroundColor Cyan
Write-Host ("        Purpur {0}  |  {1}" -f $(if ($gameVersion) { $gameVersion } else { '?' }), $PluginsDir) -ForegroundColor DarkGray
Write-Host '  ==================================================' -ForegroundColor DarkCyan
Write-Host ''
if ($script:ProxyUrl) { Write-Host ((T '  Прокси: ' '  Proxy: ') + $script:ProxyUrl) -ForegroundColor DarkGray }
if ($DryRun) {
    Write-Host (T '  Режим: только проверка (DryRun), файлы не меняются' '  Mode: check only (DryRun), no files are changed') -ForegroundColor Yellow
} else {
    Write-Host (T '  Режим: полный (проверка + скачивание + замена)' '  Mode: full (check + download + replace)') -ForegroundColor DarkGray
}

$swCheck = [System.Diagnostics.Stopwatch]::StartNew()
Write-Host ''
Write-Host (T '  Сканирование плагинов...' '  Scanning plugins...') -ForegroundColor Cyan

$jars = @(Get-ChildItem -LiteralPath $PluginsDir -Filter '*.jar' -File -ErrorAction SilentlyContinue | Sort-Object Name)
if ($jars.Count -eq 0) {
    Write-Host ''
    Write-Host ((T '  В папке plugins нет ни одного .jar: ' '  No .jar files in the plugins folder: ') + $PluginsDir) -ForegroundColor Yellow
    Write-Host (T '  Положите плагины в эту папку и запустите снова.' '  Put your plugins into this folder and run again.') -ForegroundColor DarkGray
    Write-Thanks
    Write-Host ''
    Write-Host (T '  === Готово ===' '  === Done ===') -ForegroundColor DarkCyan
    try { Stop-Transcript | Out-Null } catch { }
    Exit-App 0
}
$rows = @()
$ownHidden = 0
$seen = @{}
$badJars = 0

foreach ($jar in $jars) {
    $info = Get-JarPluginInfo $jar.FullName
    $pname = $null
    $pver = $null
    if ($info) {
        $pname = $info.Name
        $pver = $info.Version
    }
    if (-not $pname) {
        $pname = [IO.Path]::GetFileNameWithoutExtension($jar.Name)
        $badJars++
    }
    if (-not $pver) {
        $m = [regex]::Match($jar.Name, '\d+(?:\.\d+)+(?:[-+][\w\.]+)?')
        if ($m.Success) { $pver = $m.Value } else { $pver = '0' }
    }
    if (Test-OwnPlugin $pname $ownSet) { $ownHidden++; continue }
    if ($Only -and $Only.Count -gt 0) {
        $hit = $false
        foreach ($o in $Only) { if ($o -and $o.Trim() -ieq $pname) { $hit = $true; break } }
        if (-not $hit) { continue }
    }
    $key = $pname.ToLowerInvariant()
    if ($seen.ContainsKey($key)) {
        $prev = $seen[$key]
        if ((Compare-Versions $pver $prev.Version) -gt 0) {
            $prev.Version = $pver
            $prev.JarPath = $jar.FullName
            $prev.FileName = $jar.Name
        }
        continue
    }
    $row = [pscustomobject]@{
        Plugin     = $pname
        Version    = $pver
        JarPath    = $jar.FullName
        FileName   = $jar.Name
        Status     = 'OK'
        NewVersion = $null
        Url        = $null
        Urls       = $null
        Source     = $null
        Note       = $null
        NewJarPath = $null
    }
    $seen[$key] = $row
    $rows += $row
}

$entryMap = @{}
foreach ($e in @($registry.plugins)) {
    if ($e.plugin) { $entryMap[$e.plugin.ToLowerInvariant()] = $e }
}

if ($rows.Count -eq 0) {
    Write-Host ''
    Write-Host ((T '  Найдено jar: {0}, но проверять нечего (все скрыты как свои).' '  Jars found: {0}, but nothing to check (all are hidden as own).') -f $jars.Count) -ForegroundColor Yellow
    Write-Thanks
    Write-Host ''
    Write-Host (T '  === Готово ===' '  === Done ===') -ForegroundColor DarkCyan
    try { Stop-Transcript | Out-Null } catch { }
    Exit-App 0
}

Write-Host ((T '  Найдено jar: {0}   скрыто своих: {1}   к проверке: {2}' '  Jars found: {0}   own hidden: {1}   to check: {2}') -f $jars.Count, $ownHidden, $rows.Count) -ForegroundColor DarkGray
if ($badJars -gt 0) { Write-Host ((T '  Без plugin.yml: {0} (имя взято из файла)' '  Without plugin.yml: {0} (name taken from file name)') -f $badJars) -ForegroundColor DarkYellow }
Write-Host (T '  Проверка версий (GitHub/Modrinth/SpigotMC, параллельно)...' '  Checking versions (GitHub/Modrinth/SpigotMC, parallel)...') -ForegroundColor DarkGray
Write-Host ''

$checkFunctions = @('T', 'Get-NormalizedName', 'ConvertTo-VersionCore', 'Test-Prerelease', 'Compare-Versions', 'Get-JarPluginInfo', 'Invoke-CurlText', 'Invoke-CurlFile', 'Get-GitHubTags', 'Get-GitHubReleases', 'Get-GitHubAssetUrl', 'Get-ModrinthVersions', 'Get-SpigotVersion', 'Get-RowCompareVersion', 'Resolve-SpigotCheck', 'Resolve-PluginUpdate')
$fnText = New-Object System.Text.StringBuilder
foreach ($fn in $checkFunctions) {
    $def = (Get-Command -Name $fn -CommandType Function -ErrorAction SilentlyContinue).Definition
    if ($def) {
        [void]$fnText.AppendLine("function $fn {")
        [void]$fnText.AppendLine($def)
        [void]$fnText.AppendLine('}')
    }
}

$workerTemplate = @'
param($row, $entry, $gameVersion, $mirrors, $spigotUrl, $noModrinth, $timeoutSec, $proxyUrl, $lang)
Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
$ZipReady = $true
$script:Lang = $lang
$script:GithubMirrors = @($mirrors)
$script:SpigotLinks = @{}
if ($spigotUrl) { $script:SpigotLinks[$row.Plugin.ToLowerInvariant()] = $spigotUrl }
$script:GhReleaseCache = @{}
$script:ProxyUrl = $proxyUrl
$TimeoutSec = $timeoutSec
$NoModrinth = $noModrinth
__FUNCS__
Resolve-PluginUpdate -Entry $entry -LocalVersion $row.Version -GameVersion $gameVersion -Row $row
$row
'@
$workerScript = $workerTemplate.Replace('__FUNCS__', $fnText.ToString())

$parallelism = [Math]::Max(1, [Math]::Min(8, $rows.Count))
$pool = [runspacefactory]::CreateRunspacePool(1, $parallelism)
$pool.Open()
$tasks = New-Object System.Collections.ArrayList
foreach ($row in $rows) {
    $entry = $entryMap[$row.Plugin.ToLowerInvariant()]
    if (-not $entry) { $entry = [pscustomobject]@{ plugin = $row.Plugin } }
    $ps = [powershell]::Create()
    $ps.RunspacePool = $pool
    [void]$ps.AddScript($workerScript)
    [void]$ps.AddArgument($row)
    [void]$ps.AddArgument($entry)
    [void]$ps.AddArgument($gameVersion)
    [void]$ps.AddArgument($script:GithubMirrors)
    [void]$ps.AddArgument($script:SpigotLinks[$row.Plugin.ToLowerInvariant()])
    [void]$ps.AddArgument($NoModrinth.IsPresent)
    [void]$ps.AddArgument($TimeoutSec)
    [void]$ps.AddArgument($script:ProxyUrl)
    [void]$ps.AddArgument($script:Lang)
    $handle = $ps.BeginInvoke()
    [void]$tasks.Add([pscustomobject]@{ PS = $ps; Handle = $handle; Row = $row })
}

$finishedCount = 0
$total = $rows.Count
while ($tasks.Count -gt 0) {
    $pending = New-Object System.Collections.ArrayList
    foreach ($task in $tasks) {
        if ($task.Handle.IsCompleted) {
            $finishedCount++
            try {
                [void]$task.PS.EndInvoke($task.Handle)
            } catch {
                $task.Row.Status = 'ERROR'
                $task.Row.Note = $_.Exception.Message
            }
            $task.PS.Dispose()
            $r = $task.Row
            switch ($r.Status) {
                'OK' { Write-Host ("  {0} {1,-30} {2}" -f (T '[Актуален]' '[OK]').PadRight(12), $r.Plugin, $r.Version) -ForegroundColor Green }
                'UPDATE' { Write-Host ("  {0} {1,-30} {2}  ->  {3}   ({4})" -f (T '[Обновление]' '[UPDATE]').PadRight(12), $r.Plugin, $r.Version, $r.NewVersion, $r.Source) -ForegroundColor Yellow }
                'MANUAL' { Write-Host ("  {0} {1,-30} {2}  ->  {3}   ({4})" -f (T '[Вручную]' '[MANUAL]').PadRight(12), $r.Plugin, $r.Version, $r.NewVersion, $r.Note) -ForegroundColor Yellow }
                'SKIP' { Write-Host ("  {0} {1,-30} {2}   ({3})" -f (T '[Пропущен]' '[SKIP]').PadRight(12), $r.Plugin, $r.Version, $r.Note) -ForegroundColor DarkGray }
                default { Write-Host ("  {0} {1,-30} {2}   ({3})" -f (T '[Ошибка]' '[ERROR]').PadRight(12), $r.Plugin, $r.Version, $r.Note) -ForegroundColor Red }
            }
        } else {
            [void]$pending.Add($task)
        }
    }
    $tasks = $pending
    if ($tasks.Count -gt 0) { Start-Sleep -Milliseconds 80 }
}
$pool.Close()
$swCheck.Stop()

$upToDate = @($rows | Where-Object { $_.Status -eq 'OK' })
$toUpdate = @($rows | Where-Object { $_.Status -eq 'UPDATE' })
$manual = @($rows | Where-Object { $_.Status -eq 'MANUAL' })
$skipped = @($rows | Where-Object { $_.Status -eq 'SKIP' })
$failed = @($rows | Where-Object { $_.Status -eq 'ERROR' })

function Write-CheckSummary() {
    Write-Host ((T '  Итого: актуальных - {0}, к обновлению - {1}, вручную - {2}, пропущено - {3}, ошибок - {4}' '  Total: up to date - {0}, to update - {1}, manual - {2}, skipped - {3}, errors - {4}') -f $upToDate.Count, $toUpdate.Count, $manual.Count, $skipped.Count, $failed.Count) -ForegroundColor Cyan
}

if ($toUpdate.Count -eq 0) {
    Write-Host ''
    Write-Host (T '  --- ИТОГ ---' '  --- RESULT ---') -ForegroundColor Cyan
    Write-CheckSummary
    Write-Host ''
    Write-Host (T '  Обновлять нечего.' '  Nothing to update.') -ForegroundColor Green
    if ($manual.Count -gt 0) {
        Write-Host (T '  Есть версии для ручного скачивания (SpigotMC):' '  Manual downloads available (SpigotMC):') -ForegroundColor Yellow
        foreach ($m in $manual) { Write-Host ("    {0} {1} -> {2}" -f $m.Plugin, $m.Version, $m.NewVersion) -ForegroundColor Yellow }
    }
    Write-Host ((T '  Время проверки: {0} с' '  Check time: {0} s') -f [Math]::Round($swCheck.Elapsed.TotalSeconds, 1)) -ForegroundColor Cyan
    Write-Thanks
    Write-Host ''
    Write-Host (T '  === Готово ===' '  === Done ===') -ForegroundColor DarkCyan
    try { Stop-Transcript | Out-Null } catch { }
    Exit-App 0
}

if ($DryRun) {
    Write-Host ''
    Write-Host (T '  --- ИТОГ ---' '  --- RESULT ---') -ForegroundColor Cyan
    Write-CheckSummary
    Write-Host ''
    Write-Host (T '  DryRun: доступные обновления не применялись.' '  DryRun: available updates were not applied.') -ForegroundColor Yellow
    Write-Host ((T '  Время проверки: {0} с' '  Check time: {0} s') -f [Math]::Round($swCheck.Elapsed.TotalSeconds, 1)) -ForegroundColor Cyan
    Write-Thanks
    Write-Host ''
    Write-Host (T '  === Готово ===' '  === Done ===') -ForegroundColor DarkCyan
    try { Stop-Transcript | Out-Null } catch { }
    Exit-App 0
}

$javaProcs = @(Get-Process -Name java, javaw -ErrorAction SilentlyContinue)
if ($javaProcs.Count -gt 0 -and -not $Force) {
    Write-Host ''
    Write-Bad (T '  Сервер запущен (java.exe). Остановите сервер или запустите с -Force.' '  Server is running (java.exe). Stop it or run with -Force.')
    Write-Host ((T '  Время проверки: {0} с' '  Check time: {0} s') -f [Math]::Round($swCheck.Elapsed.TotalSeconds, 1)) -ForegroundColor Cyan
    try { Stop-Transcript | Out-Null } catch { }
    Exit-App 3
}

$tmpRoot = Join-Path $env:TEMP ('PluginUpdater_' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null

$swUpdate = [System.Diagnostics.Stopwatch]::StartNew()
Write-Host ''
Write-Host ((T '  --- ОБНОВЛЕНИЕ ({0}) ---' '  --- UPDATING ({0}) ---') -f $toUpdate.Count) -ForegroundColor Cyan

$applyFailed = @()
$speedSamples = @()
foreach ($row in $toUpdate) {
    Write-Host ''
    Write-Host ("  >>> {0}: {1} -> {2}" -f $row.Plugin, $row.Version, $row.NewVersion) -ForegroundColor White
    $safeName = ($row.Plugin -replace '[^\w\.\-]', '_')
    $safeVer = ($row.NewVersion -replace '[^\w\.\-]', '_')
    $downloaded = Join-Path $tmpRoot ($safeName + '.jar')
    $ok = $false
    try {
        $sources = @($row.Urls | Where-Object { $_ })
        if ($sources.Count -eq 0) { throw (T 'нет ссылок для скачивания' 'no download URLs') }
        $info = $null
        $plans = @(
            [pscustomobject]@{ Seconds = 45; Speed = '25600'; Reverse = $false },
            [pscustomobject]@{ Seconds = 900; Speed = '4096'; Reverse = $true }
        )
        foreach ($plan in $plans) {
            if ($ok) { break }
            $ordered = @($sources)
            if ($plan.Reverse -and $ordered.Count -gt 1) {
                [array]::Reverse($ordered)
            }
            $si = 0
            foreach ($u in $ordered) {
                if ($ok) { break }
                $si++
                try {
                    Write-Host ((T '    Источник {0}/{1} (лимит {2} с)...' '    Source {0}/{1} (timeout {2} s)...') -f $si, $sources.Count, $plan.Seconds) -ForegroundColor Gray
                    $dlSw = [System.Diagnostics.Stopwatch]::StartNew()
                    $bps = Invoke-CurlFile -Url $u -OutFile $downloaded -MaxSeconds $plan.Seconds -SpeedLimit $plan.Speed
                    $dlSw.Stop()
                    $info = Test-DownloadedJar -Path $downloaded -ExpectedName $row.Plugin
                    $ok = $true
                    $sizeMb = (Get-Item -LiteralPath $downloaded).Length / 1MB
                    $mbps = $bps / 1MB
                    $speedSamples += $mbps
                    Write-Host ((T '    {0:N1} МБ за {1:N1} с — {2:N2} МБ/с' '    {0:N1} MB in {1:N1} s — {2:N2} MB/s') -f $sizeMb, $dlSw.Elapsed.TotalSeconds, $mbps) -ForegroundColor Gray
                    if ($mbps -lt 1) { Write-Host (T '    Внимание: скорость ниже 1 МБ/с' '    Warning: speed is below 1 MB/s') -ForegroundColor Yellow }
                } catch {
                    Write-Host ((T '    Не удалось: {0}' '    Failed: {0}') -f $_.Exception.Message) -ForegroundColor DarkYellow
                }
            }
        }
        if (-not $ok) { throw (T 'все источники недоступны' 'all sources are unavailable') }
        if ($row.NewVersion -and $info.Version -and (Compare-Versions $info.Version $row.NewVersion) -ne 0) {
            Write-Host ((T '    Версия в jar: {0} (источник заявлял {1})' '    Jar version: {0} (source claimed {1})') -f $info.Version, $row.NewVersion) -ForegroundColor DarkYellow
        }
        $backup = Save-OldJar -JarPath $row.JarPath -PluginName $row.Plugin -OldVersion $row.Version -NewVersion $row.NewVersion
        Write-Host ((T '    Бэкап: {0}' '    Backup: {0}') -f $backup.Path) -ForegroundColor Gray
        Write-Host ((T '    Git: commit + tag {0}' '    Git: commit + tag {0}') -f $backup.Tag) -ForegroundColor Gray

        $target = Join-Path $PluginsDir ($safeName + '-' + $safeVer + '.jar')
        if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Force }
        Remove-Item -LiteralPath $row.JarPath -Force
        try {
            Move-Item -LiteralPath $downloaded -Destination $target -Force
        } catch {
            Copy-Item -LiteralPath $downloaded -Destination $target -Force
            Remove-Item -LiteralPath $downloaded -Force -ErrorAction SilentlyContinue
        }
        if (-not (Test-Path -LiteralPath $target)) { throw (T 'новый jar не появился в plugins' 'new jar did not appear in plugins') }
        Write-Host ((T '    Готово: {0}' '    Done: {0}') -f (Split-Path -Leaf $target)) -ForegroundColor Green
        $row.Status = 'UPDATED'
        $row.NewJarPath = $target
        $ok = $true
    } catch {
        Write-Host ((T '    ОШИБКА: {0}' '    ERROR: {0}') -f $_.Exception.Message) -ForegroundColor Red
        if (-not $ok -and (Test-Path -LiteralPath $row.JarPath)) {
            Write-Host (T '    Старый jar не тронут.' '    The old jar was left untouched.') -ForegroundColor DarkGray
        }
        $row.Status = 'FAILED'
        $row.Note = $_.Exception.Message
        $applyFailed += $row.Plugin
    }
}

$swUpdate.Stop()

if (Test-Path -LiteralPath $tmpRoot) { Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ''
$updated = @($rows | Where-Object { $_.Status -eq 'UPDATED' })
$finalFailed = @($rows | Where-Object { $_.Status -eq 'FAILED' -or $_.Status -eq 'ERROR' })

Write-Host ''
Write-Host (T '  --- СВОДКА ---' '  --- SUMMARY ---') -ForegroundColor Cyan
Write-Host ((T '  Обновлено: {0}' '  Updated: {0}') -f $updated.Count) -ForegroundColor Green
if ($finalFailed.Count -gt 0) {
    Write-Host ((T '  Ошибки: {0}' '  Errors: {0}') -f (($finalFailed | ForEach-Object { $_.Plugin }) -join ', ')) -ForegroundColor Red
} else {
    Write-Host (T '  Ошибки: нет' '  Errors: none') -ForegroundColor Green
}
Write-Host ((T '  Старые версии: {0}' '  Old versions: {0}') -f $BackupDir) -ForegroundColor Gray
Write-Host ((T '  Время проверки: {0} с' '  Check time: {0} s') -f [Math]::Round($swCheck.Elapsed.TotalSeconds, 1)) -ForegroundColor Cyan
Write-Host ((T '  Время обновления: {0} с' '  Update time: {0} s') -f [Math]::Round($swUpdate.Elapsed.TotalSeconds, 1)) -ForegroundColor Cyan
if ($speedSamples.Count -gt 0) {
    $sp = $speedSamples | Measure-Object -Average -Minimum
    Write-Host ((T '  Скорость сети: средняя {0:N2} МБ/с, минимальная {1:N2} МБ/с' '  Network speed: average {0:N2} MB/s, minimum {1:N2} MB/s') -f $sp.Average, $sp.Minimum) -ForegroundColor Cyan
    if ($sp.Average -lt 1) {
        Write-Host (T '  Внимание: канал медленнее 1 МБ/с — крупные jar качаются дольше.' '  Warning: bandwidth is below 1 MB/s — large jars take longer.') -ForegroundColor Yellow
    }
}
Write-Host ((T '  Лог: {0}' '  Log: {0}') -f $LogFile) -ForegroundColor DarkGray
Write-Thanks
Write-Host ''
Write-Host (T '  === Готово ===' '  === Done ===') -ForegroundColor DarkCyan

try { Stop-Transcript | Out-Null } catch { }
if ($finalFailed.Count -gt 0) { Exit-App 1 }
Exit-App 0
