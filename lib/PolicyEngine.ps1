# FCKWIN Core Library: Declarative Policy Engine, gpedit.msc Registry.pol sync & Default User hive

Set-StrictMode -Version Latest

$script:PolTypeLoaded = $false

function Initialize-PolWriter {
    if ($script:PolTypeLoaded) { return }
    if (-not ('Fckwin.RegistryPol' -as [type])) {
        $cs = @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace Fckwin {
    public class PolEntry {
        public string Key;
        public string ValueName;
        public uint Type;
        public byte[] Data;
    }

    public static class RegistryPol {
        private static readonly byte[] Header = new byte[] { 0x50, 0x52, 0x65, 0x67, 0x01, 0x00, 0x00, 0x00 };

        public static List<PolEntry> Read(string path) {
            var list = new List<PolEntry>();
            if (!File.Exists(path)) return list;
            byte[] bytes = File.ReadAllBytes(path);
            if (bytes.Length < 8) return list;
            int i = 8;
            while (i + 2 < bytes.Length) {
                if (BitConverter.ToUInt16(bytes, i) != '[') break;
                i += 2;
                string key = ReadUtf16Z(bytes, ref i);
                i += 2; // ';'
                string val = ReadUtf16Z(bytes, ref i);
                i += 2; // ';'
                uint type = BitConverter.ToUInt32(bytes, i); i += 4;
                i += 2; // ';'
                uint size = BitConverter.ToUInt32(bytes, i); i += 4;
                i += 2; // ';'
                byte[] data = new byte[size];
                Array.Copy(bytes, i, data, 0, (int)size);
                i += (int)size;
                i += 2; // ']'
                list.Add(new PolEntry { Key = key, ValueName = val, Type = type, Data = data });
            }
            return list;
        }

        private static string ReadUtf16Z(byte[] b, ref int i) {
            int start = i;
            while (i + 1 < b.Length && !(b[i] == 0 && b[i + 1] == 0)) i += 2;
            string s = Encoding.Unicode.GetString(b, start, i - start);
            i += 2;
            return s;
        }

        public static void Write(string path, List<PolEntry> entries) {
            string dir = Path.GetDirectoryName(path);
            if (!Directory.Exists(dir)) Directory.CreateDirectory(dir);
            if (entries.Count == 0) {
                if (File.Exists(path)) {
                    File.SetAttributes(path, FileAttributes.Normal);
                    File.Delete(path);
                }
                return;
            }
            string tmp = path + ".tmp";
            using (var ms = new MemoryStream()) {
                ms.Write(Header, 0, Header.Length);
                byte[] lbr = Encoding.Unicode.GetBytes("[");
                byte[] rbr = Encoding.Unicode.GetBytes("]");
                byte[] sep = Encoding.Unicode.GetBytes(";");
                byte[] nul = new byte[] { 0, 0 };
                foreach (var e in entries) {
                    ms.Write(lbr, 0, 2);
                    byte[] kb = Encoding.Unicode.GetBytes(e.Key);
                    ms.Write(kb, 0, kb.Length); ms.Write(nul, 0, 2);
                    ms.Write(sep, 0, 2);
                    byte[] vb = Encoding.Unicode.GetBytes(e.ValueName);
                    ms.Write(vb, 0, vb.Length); ms.Write(nul, 0, 2);
                    ms.Write(sep, 0, 2);
                    ms.Write(BitConverter.GetBytes(e.Type), 0, 4);
                    ms.Write(sep, 0, 2);
                    ms.Write(BitConverter.GetBytes((uint)e.Data.Length), 0, 4);
                    ms.Write(sep, 0, 2);
                    ms.Write(e.Data, 0, e.Data.Length);
                    ms.Write(rbr, 0, 2);
                }
                File.WriteAllBytes(tmp, ms.ToArray());
            }
            if (File.Exists(path)) {
                File.SetAttributes(path, FileAttributes.Normal);
                File.Delete(path);
            }
            File.Move(tmp, path);
        }
    }
}
'@
        Add-Type -TypeDefinition $cs -Language CSharp -ErrorAction Stop
    }
    $script:PolTypeLoaded = $true
}

function Convert-PsPathToPolKey {
    param([Parameter(Mandatory)][string]$PsPath)
    return ($PsPath -replace '^HK(LM|CU):\\', '')
}

function Sync-GpeditPolicies {
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][array]$Entries,
        [switch]$Remove,
        [switch]$DryRun
    )
    if (-not $Context.OsInfo.HasGpedit) { return }
    $gpeditEntries = @($Entries | Where-Object { $_.PSObject.Properties['gpeditSync'] -and $_.gpeditSync })
    if ($gpeditEntries.Count -eq 0) { return }

    if ($DryRun) {
        $verb = if ($Remove) { 'REMOVE' } else { 'SYNC' }
        Write-FckLog -Level 'DRYRUN' -Message "GPEDIT $verb $($gpeditEntries.Count) entries to Registry.pol" -LogFile $Context.LogFile -Silent:$Context.Silent
        return
    }

    Initialize-PolWriter
    $gpRoot = Join-Path $env:SystemRoot 'System32\GroupPolicy'
    $machineChanged = $false
    $userChanged = $false

    foreach ($scope in @('Machine', 'User')) {
        $scoped = @($gpeditEntries | Where-Object { $_.scope -eq $scope })
        if ($scoped.Count -eq 0) { continue }
        $polPath = Join-Path $gpRoot "$scope\Registry.pol"
        $list = [Fckwin.RegistryPol]::Read($polPath)

        foreach ($e in $scoped) {
            $k = Convert-PsPathToPolKey -PsPath $e.path
            $n = [string]$e.name
            for ($idx = $list.Count - 1; $idx -ge 0; $idx--) {
                if ($list[$idx].Key -ieq $k -and ($list[$idx].ValueName -ieq $n -or $list[$idx].ValueName -ieq "**del.$n")) {
                    $list.RemoveAt($idx)
                }
            }
            if (-not $Remove) {
                $pe = New-Object Fckwin.PolEntry
                $pe.Key = $k
                $pe.ValueName = $n
                if ($e.type -eq 'DWord') {
                    $pe.Type = [uint32]4
                    $pe.Data = [BitConverter]::GetBytes([int32]$e.value)
                } else {
                    $pe.Type = [uint32]1
                    $pe.Data = [System.Text.Encoding]::Unicode.GetBytes(([string]$e.value) + "`0")
                }
                $list.Add($pe) | Out-Null
            }
        }
        [Fckwin.RegistryPol]::Write($polPath, $list)
        if ($scope -eq 'Machine') { $machineChanged = $true } else { $userChanged = $true }
    }

    if ($machineChanged -or $userChanged) {
        Update-GptIni -GpRoot $gpRoot -MachineChanged:$machineChanged -UserChanged:$userChanged
    }
}

function Update-GptIni {
    param([string]$GpRoot, [switch]$MachineChanged, [switch]$UserChanged)
    $gptPath = Join-Path $GpRoot 'gpt.ini'
    $ver = 0
    $mExt = '[{35378EAC-683F-11D2-A89A-00C04FBBCFA2}{D02B1F72-3407-48AE-BA88-E8213C6761F1}]'
    $uExt = '[{35378EAC-683F-11D2-A89A-00C04FBBCFA2}{D02B1F73-3407-48AE-BA88-E8213C6761F1}]'

    if (Test-Path -LiteralPath $gptPath) {
        $text = [System.IO.File]::ReadAllText($gptPath)
        if ($text -match 'Version=(\d+)') { $ver = [int]$Matches[1] }
    }
    $machVer = ($ver -band 0xFFFF)
    $userVer = (($ver -shr 16) -band 0xFFFF)
    if ($MachineChanged) { $machVer++ }
    if ($UserChanged) { $userVer++ }
    $newVer = ($userVer -shl 16) -bor $machVer

    $lines = @(
        '[General]'
        "gPCMachineExtensionNames=$mExt"
        "gPCUserExtensionNames=$uExt"
        "Version=$newVer"
    )
    Write-Utf8NoBom -Path $gptPath -Content (($lines -join "`r`n") + "`r`n")
}

function Get-ModulePolicyEntries {
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$ModuleName
    )
    $modCfg = $Context.Profile.modules.$ModuleName
    $entries = @()
    foreach ($e in $Context.Policies.entries) {
        if ($e.module -ne $ModuleName) { continue }
        if ($e.PSObject.Properties['subFlag'] -and $e.subFlag) {
            $flagName = [string]$e.subFlag
            if (-not ($modCfg.PSObject.Properties[$flagName] -and $modCfg.$flagName)) { continue }
        }
        $entries += $e
    }
    return $entries
}

function Test-PolicyEntries {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$ModuleName)
    $drifts = @()
    foreach ($e in @(Get-ModulePolicyEntries -Context $Context -ModuleName $ModuleName)) {
        $cur = Get-RegistryValueSafe -Path $e.path -Name $e.name
        if (-not $cur.Exists -or ([string]$cur.Value -ne [string]$e.value)) {
            $drifts += "Policy [$($e.id)] $($e.path)\$($e.name) != $($e.value)"
        }
    }
    return $drifts
}

function Invoke-PolicyEntries {
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$ModuleName,
        [switch]$DryRun
    )
    $entries = @(Get-ModulePolicyEntries -Context $Context -ModuleName $ModuleName)
    $applied = 0
    $skipped = 0
    foreach ($e in $entries) {
        $cur = Get-RegistryValueSafe -Path $e.path -Name $e.name
        if ($cur.Exists -and ([string]$cur.Value -eq [string]$e.value)) {
            $skipped++
            continue
        }
        $ign = [bool]($e.PSObject.Properties['ignoreAccessDenied'] -and $e.ignoreAccessDenied)
        Set-RegistryValueSafe -Path $e.path -Name $e.name -Type $e.type -Value $e.value -DryRun:$DryRun -IgnoreAccessDenied:$ign -LogFile $Context.LogFile -Silent:$Context.Silent
        $applied++
    }
    if ($applied -gt 0) {
        Sync-GpeditPolicies -Context $Context -Entries $entries -DryRun:$DryRun
    }
    return [PSCustomObject]@{ Applied = $applied; Skipped = $skipped }
}

function Undo-PolicyEntries {
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$ModuleName,
        [switch]$DryRun
    )
    $entries = @(Get-ModulePolicyEntries -Context $Context -ModuleName $ModuleName)
    $reverted = 0
    foreach ($e in $entries) {
        $ign = [bool]($e.PSObject.Properties['ignoreAccessDenied'] -and $e.ignoreAccessDenied)
        if ($e.originalValue -eq '<RemoveEntry>') {
            if (Remove-RegistryValueSafe -Path $e.path -Name $e.name -DryRun:$DryRun -LogFile $Context.LogFile -Silent:$Context.Silent) {
                $reverted++
            }
        } else {
            Set-RegistryValueSafe -Path $e.path -Name $e.name -Type $e.type -Value $e.originalValue -DryRun:$DryRun -IgnoreAccessDenied:$ign -LogFile $Context.LogFile -Silent:$Context.Silent
            $reverted++
        }
    }
    if ($entries.Count -gt 0) {
        Sync-GpeditPolicies -Context $Context -Entries $entries -Remove -DryRun:$DryRun
    }
    return $reverted
}

function Invoke-WithDefaultUserHive {
    param(
        [Parameter(Mandatory)][scriptblock]$Action,
        [switch]$DryRun,
        [string]$LogFile,
        [switch]$Silent
    )
    $datPath = 'C:\Users\Default\NTUSER.DAT'
    if (-not (Test-Path -LiteralPath $datPath)) { return }
    if ($DryRun) {
        Write-FckLog -Level 'DRYRUN' -Message "MOUNT $datPath -> apply Default User keys -> UNLOAD" -LogFile $LogFile -Silent:$Silent
        return
    }
    $mountName = "FCKWIN_Default_$([Guid]::NewGuid().ToString('N').Substring(0,8))"
    $hiveKey = "HKU\$mountName"
    $psRoot = "Registry::HKEY_USERS\$mountName"
    $loadRes = Invoke-NativeSafe -FilePath 'reg.exe' -ArgumentList @('load', $hiveKey, $datPath)
    if ($loadRes.ExitCode -ne 0) {
        Write-FckLog -Level 'WARN' -Message "Failed to mount Default User hive ($datPath): $($loadRes.StdErr)" -LogFile $LogFile -Silent:$Silent
        return
    }
    try {
        & $Action $psRoot
    } finally {
        [GC]::Collect()
        [GC]::WaitForPendingFinalizers()
        $unloadRes = Invoke-NativeSafe -FilePath 'reg.exe' -ArgumentList @('unload', $hiveKey)
        if ($unloadRes.ExitCode -ne 0) {
            Start-Sleep -Milliseconds 300
            [GC]::Collect()
            [GC]::WaitForPendingFinalizers()
            $unloadRes = Invoke-NativeSafe -FilePath 'reg.exe' -ArgumentList @('unload', $hiveKey)
            if ($unloadRes.ExitCode -ne 0) {
                Write-FckLog -Level 'WARN' -Message "Failed to unload Default User hive ($hiveKey): $($unloadRes.StdErr)" -LogFile $LogFile -Silent:$Silent
            }
        }
    }
}
