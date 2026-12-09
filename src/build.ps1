param(
    [string]$OutputFile
)

$ErrorActionPreference = 'Stop'
$srcDir = $PSScriptRoot
$root = Split-Path -Parent $srcDir
$ps1 = Join-Path $srcDir 'PluginUpdater.ps1'
if (-not $OutputFile) { $OutputFile = Join-Path $root 'PluginUpdater.exe' }

$text = [IO.File]::ReadAllText($ps1, [Text.Encoding]::UTF8)
$b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($text))
$chunks = @()
for ($i = 0; $i -lt $b64.Length; $i += 200) {
    $chunks += '"' + $b64.Substring($i, [Math]::Min(200, $b64.Length - $i)) + '"'
}
$dataExpr = $chunks -join " + `r`n        "

$code = @"
using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Text;

[assembly: AssemblyTitle("Thanks for using my script :)")]
[assembly: AssemblyDescription("PluginUpdater")]
[assembly: AssemblyProduct("PluginUpdater")]
[assembly: AssemblyCopyright("PnsNsrl")]
[assembly: AssemblyVersion("1.0.0.0")]
[assembly: AssemblyFileVersion("1.0.0.0")]
[assembly: AssemblyInformationalVersion("1.0")]

internal static class Program
{
    private static int Main(string[] args)
    {
        string home = AppDomain.CurrentDomain.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar);
        string script = Encoding.UTF8.GetString(Convert.FromBase64String(ScriptData));
        string temp = Path.Combine(Path.GetTempPath(), "PluginUpdater_" + Guid.NewGuid().ToString("N") + ".ps1");
        File.WriteAllText(temp, script, new UTF8Encoding(true));
        StringBuilder sb = new StringBuilder();
        sb.Append("-STA -NoProfile -ExecutionPolicy Bypass -File \"").Append(temp).Append('"');
        foreach (string a in args)
        {
            sb.Append(' ').Append('"').Append(a.Replace("\"", "\\\"")).Append('"');
        }
        ProcessStartInfo psi = new ProcessStartInfo("powershell.exe", sb.ToString());
        psi.UseShellExecute = false;
        psi.WorkingDirectory = home;
        psi.EnvironmentVariables["PLUGINUPDATER_HOME"] = home;
        int code;
        try
        {
            Process p = Process.Start(psi);
            p.WaitForExit();
            code = p.ExitCode;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex.Message);
            code = 1;
        }
        try { File.Delete(temp); } catch { }
        return code;
    }

    private const string ScriptData =
        $dataExpr;
}
"@

$csFile = Join-Path $srcDir '_launcher.cs'
[IO.File]::WriteAllText($csFile, $code, (New-Object Text.UTF8Encoding $true))

$ico = Join-Path $srcDir 'PluginUpdater.ico'
$png = Get-ChildItem -LiteralPath $root -Filter '*.png' -File -ErrorAction SilentlyContinue | Select-Object -First 1
if ($png) {
    Add-Type -AssemblyName System.Drawing
    $img = [System.Drawing.Image]::FromFile($png.FullName)
    $sizes = @(16, 24, 32, 48, 64, 128, 256)
    $frames = New-Object System.Collections.ArrayList
    foreach ($s in $sizes) {
        $bmp = New-Object System.Drawing.Bitmap($s, $s)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $g.DrawImage($img, 0, 0, $s, $s)
        $g.Dispose()
        $ms = New-Object System.IO.MemoryStream
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        $bmp.Dispose()
        [void]$frames.Add($ms.ToArray())
        $ms.Dispose()
    }
    $img.Dispose()
    $fs = [IO.File]::Create($ico)
    $bw = New-Object IO.BinaryWriter($fs)
    $bw.Write([UInt16]0)
    $bw.Write([UInt16]1)
    $bw.Write([UInt16]$sizes.Count)
    $offset = 6 + 16 * $sizes.Count
    for ($i = 0; $i -lt $sizes.Count; $i++) {
        $s = $sizes[$i]
        $dim = if ($s -ge 256) { 0 } else { $s }
        $data = $frames[$i]
        $bw.Write([byte]$dim)
        $bw.Write([byte]$dim)
        $bw.Write([byte]0)
        $bw.Write([byte]0)
        $bw.Write([UInt16]1)
        $bw.Write([UInt16]32)
        $bw.Write([UInt32]$data.Length)
        $bw.Write([UInt32]$offset)
        $offset += $data.Length
    }
    foreach ($d in $frames) { $bw.Write($d) }
    $bw.Close()
    $fs.Close()
}

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
$cscArgs = @('/nologo', '/target:exe', '/optimize+', "/out:$OutputFile")
if (Test-Path -LiteralPath $ico) { $cscArgs += "/win32icon:$ico" }
$cscArgs += $csFile
& $csc @cscArgs
if ($LASTEXITCODE -ne 0) { throw "csc failed: $LASTEXITCODE" }
Remove-Item -LiteralPath $csFile -Force -ErrorAction SilentlyContinue
Write-Host ("Built: " + $OutputFile) -ForegroundColor Green
