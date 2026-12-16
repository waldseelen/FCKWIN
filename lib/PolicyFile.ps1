# Read-only Registry.pol parser. Local Group Policy rewrites these values on refresh, so an Undo of a
# value pinned here does not last. Never returns partial results: any structural error throws POL_PARSE.
function Get-FckPolEntries($Path) {
    if (-not [IO.File]::Exists($Path)) { return ,@() }
    [byte[]]$b = [IO.File]::ReadAllBytes($Path)
    $n = $b.Length
    $fail = {
        param([string]$Why, [int]$At)
        Stop-Fck POL_PARSE ("{0}: {1} at offset {2}" -f $Path, $Why, $At)
    }
    if ($n -lt 8) { & $fail 'truncated header' 0 }
    if ([Text.Encoding]::ASCII.GetString($b, 0, 4) -cne 'PReg') { & $fail 'bad signature' 0 }
    if ([BitConverter]::ToUInt32($b, 4) -ne 1) { & $fail 'unsupported version' 4 }
    $str = {
        param([ref]$Pos)
        $s = $Pos.Value
        $t = $s
        while (($s + 1) -lt $n -and -not ($b[$s] -eq 0 -and $b[$s + 1] -eq 0)) { $s += 2 }
        if (($s + 1) -ge $n) { & $fail 'unterminated string' $t }
        $Pos.Value = $s + 2
        [Text.Encoding]::Unicode.GetString($b, $t, $s - $t)
    }
    $sep = {
        param([ref]$Pos, [int]$Ch)
        if (($Pos.Value + 1) -ge $n -or $b[$Pos.Value] -ne $Ch -or $b[$Pos.Value + 1] -ne 0) {
            & $fail ('missing separator 0x{0:X2}' -f $Ch) $Pos.Value
        }
        $Pos.Value += 2
    }
    $res = New-Object System.Collections.ArrayList
    $i = 8
    while ($i -lt $n) {
        & $sep ([ref]$i) 0x5B
        $key = & $str ([ref]$i)
        & $sep ([ref]$i) 0x3B
        $name = & $str ([ref]$i)
        & $sep ([ref]$i) 0x3B
        if (($i + 4) -gt $n) { & $fail 'truncated type' $i }
        $type = [int][BitConverter]::ToUInt32($b, $i); $i += 4
        & $sep ([ref]$i) 0x3B
        if (($i + 4) -gt $n) { & $fail 'truncated size' $i }
        $size = [int][BitConverter]::ToUInt32($b, $i); $i += 4
        & $sep ([ref]$i) 0x3B
        if ($size -lt 0 -or $size -gt ($n - $i)) { & $fail 'data overrun' $i }
        $dataAt = $i
        [byte[]]$raw = [byte[]]::new($size)
        [Array]::Copy($b, $i, $raw, 0, $size)
        $i += $size
        & $sep ([ref]$i) 0x5D
        $val = $raw
        switch ($type) {
            1 { $val = [Text.Encoding]::Unicode.GetString($raw).TrimEnd([char]0) }
            2 { $val = [Text.Encoding]::Unicode.GetString($raw).TrimEnd([char]0) }
            4 { if ($raw.Length -ne 4) { & $fail 'bad DWORD size' $dataAt }; $val = [BitConverter]::ToInt32($raw, 0) }
            11 { if ($raw.Length -ne 8) { & $fail 'bad QWORD size' $dataAt }; $val = [BitConverter]::ToInt64($raw, 0) }
        }
        $dir = $name.StartsWith('**del.', 'OrdinalIgnoreCase') -or $name.StartsWith('**delvals.', 'OrdinalIgnoreCase') -or
            [string]::Equals($name, '**deletevalues', 'OrdinalIgnoreCase') -or [string]::Equals($name, '**securekey', 'OrdinalIgnoreCase')
        $null = $res.Add([pscustomobject]@{ Key = $key; Name = $name; Type = $type; Data = $val; Directive = $dir })
    }
    return ,$res.ToArray()
}

# Set of "HIVE:\key|name" (upper-invariant) for values present in local Machine/User Registry.pol.
function Get-FckPinnedSet($Root = "$env:SystemRoot\System32\GroupPolicy") {
    $set = New-Object 'Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($p in @(@{ Hive='HKLM:\'; File='Machine' }, @{ Hive='HKCU:\'; File='User' })) {
        $entries = Get-FckPolEntries "$Root\$($p.File)\Registry.pol"  # assign first: the array is returned as one object
        foreach ($e in $entries) {
            if (!$e.Directive) { [void]$set.Add("$($p.Hive)$($e.Key)|$($e.Name)") }
        }
    }
    return ,$set
}
