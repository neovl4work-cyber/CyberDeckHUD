# CyberDeck HUD: top process per resource for tile hover (CPU / GPU / GPU VRAM / RAM / DISK IO).
# Output (one line per metric, ASCII):
#   CPU|<name>|<percent of total CPU, 0..100>
#   RAM|<name>|<bytes, private working set>
#   IO|<name>|<bytes/sec, read+write>
#   GPU|<name>|<percent, sum of GPU Engine Utilization Percentage for the pid, capped 100>
#   GMEM|<name>|<bytes, Dedicated + Shared GPU memory of the pid>
# Missing metrics are simply omitted.
$ErrorActionPreference = 'SilentlyContinue'
$out = New-Object System.Collections.Generic.List[string]

# ---- CPU / RAM / IO: Win32_PerfFormattedData_PerfProc_Process ----
$procs = Get-CimInstance Win32_PerfFormattedData_PerfProc_Process
if ($procs) {
    $cores = [Math]::Max(1, [Environment]::ProcessorCount)
    $cpuName = $null; $cpuVal = -1.0
    $ramName = $null; $ramVal = -1.0
    $ioName  = $null; $ioVal  = -1.0
    $skipNames = @('Memory Compression', 'System', 'Registry', 'Secure System', 'System Idle Process', 'Idle', 'vmmem', 'vmmemWSL')
    foreach ($p in $procs) {
        $n = ([string]$p.Name).Trim()
        if ($n -eq '_Total' -or $n -eq 'Idle' -or $n.StartsWith('_')) { continue }
        if ([int]$p.IDProcess -eq $PID) { continue }  # exclude this helper PowerShell run
        $n = ($n -replace '#\d+$', '')
        if ($skipNames -contains $n) { continue }     # pseudo/system processes, not applications
        $c = [double]$p.PercentProcessorTime / $cores
        if ($c -gt $cpuVal) { $cpuVal = $c; $cpuName = $n }
        $r = [double]$p.WorkingSetPrivate
        if ($r -gt $ramVal) { $ramVal = $r; $ramName = $n }
        $i = [double]$p.IODataBytesPersec
        if ($i -gt $ioVal) { $ioVal = $i; $ioName = $n }
    }
    if ($cpuName) { $out.Add(('CPU|{0}|{1}' -f $cpuName, [Math]::Round($cpuVal))) }
    if ($ramName) { $out.Add(('RAM|{0}|{1}' -f $ramName, [Math]::Round($ramVal))) }
    if ($ioName -and $ioVal -gt 0) { $out.Add(('IO|{0}|{1}' -f $ioName, [Math]::Round($ioVal))) }
}

# ---- GPU / GPU memory per process: WDDM GPU performance counters ----
$names = @{}
try {
    foreach ($pr in Get-Process) { $names[[int]$pr.Id] = $pr.ProcessName }
} catch { }

$gpuVal = @{}
try {
    $engines = Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine
    foreach ($e in $engines) {
        if ([string]$e.Name -match '^pid_(\d+)_') {
            $id = [int]$Matches[1]
            if ($id -le 0) { continue }
            $gpuVal[$id] = [double]$gpuVal[$id] + [double]$e.UtilizationPercentage
        }
    }
} catch { }
$bestPid = $null; $bestVal = -1.0
foreach ($k in $gpuVal.Keys) {
    if ($gpuVal[$k] -gt $bestVal) { $bestVal = $gpuVal[$k]; $bestPid = $k }
}
if ($bestPid -ne $null -and $bestVal -gt 0.05) {
    $nm = $names[[int]$bestPid]
    if (-not $nm) { $nm = 'pid ' + $bestPid }
    $v = [Math]::Min(100.0, $bestVal)
    $out.Add(('GPU|{0}|{1}' -f $nm, [Math]::Round($v)))
}

$memVal = @{}
try {
    $mem = Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory
    foreach ($m in $mem) {
        if ([string]$m.Name -match '^pid_(\d+)_') {
            $id = [int]$Matches[1]
            if ($id -le 0) { continue }
            $memVal[$id] = [double]$memVal[$id] + [double]$m.DedicatedUsage + [double]$m.SharedUsage
        }
    }
} catch { }
$bestPid = $null; $bestVal = -1.0
foreach ($k in $memVal.Keys) {
    if ($memVal[$k] -gt $bestVal) { $bestVal = $memVal[$k]; $bestPid = $k }
}
if ($bestPid -ne $null -and $bestVal -gt 0) {
    $nm = $names[[int]$bestPid]
    if (-not $nm) { $nm = 'pid ' + $bestPid }
    $out.Add(('GMEM|{0}|{1}' -f $nm, [Math]::Round($bestVal)))
}

# ---- Network: top process by ESTABLISHED external TCP connections ----
# Windows does not expose per-process network throughput to a non-elevated process,
# so the closest lightweight signal is who holds the most external TCP connections.
$conns = @{}
try {
    $lines = & netstat.exe -ano -p tcp 2>$null
    foreach ($line in $lines) {
        if ([string]$line -match '^\s*TCP\s+(\S+)\s+(\S+)\s+ESTABLISHED\s+(\d+)\s*$') {
            $remote = $Matches[2]
            $procId = [int]$Matches[3]
            if ($remote -match '^(127\.|0\.0\.0\.0:|\[::|\[::1\])') { continue }
            $conns[$procId] = 1 + [int]$conns[$procId]
        }
    }
} catch { }
$bestPid = $null; $bestVal = 0
foreach ($k in $conns.Keys) {
    if ($conns[$k] -gt $bestVal) { $bestVal = $conns[$k]; $bestPid = $k }
}
if ($bestPid -ne $null -and $bestVal -gt 0) {
    $nm = $names[[int]$bestPid]
    if (-not $nm) {
        $pr = Get-Process -Id $bestPid -ErrorAction SilentlyContinue
        if ($pr) { $nm = $pr.ProcessName } else { $nm = 'pid ' + $bestPid }
    }
    $out.Add(('NET|{0}|{1}' -f $nm, $bestVal))
}

[Console]::Out.WriteLine(($out -join "`n"))
