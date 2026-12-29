# CyberDeck HUD: GPU load from Windows GPU performance counters (Intel / AMD / any WDDM adapter).
# Sums "GPU Engine\Utilization Percentage" per engine type across all processes,
# then prints the maximum across engine types (same idea as Task Manager's GPU utilization).
# Output: a number 0..100 (or NA only if the GPU Engine counter set is unavailable).
$ErrorActionPreference = 'SilentlyContinue'
$samples = $null
for ($try = 0; $try -lt 3; $try++) {
    try {
        $c = Get-Counter '\GPU Engine(*)\Utilization Percentage' -ErrorAction Stop
        if ($null -ne $c) { $samples = $c.CounterSamples }
        break
    } catch {
        $samples = $null
        if ($try -lt 2) { Start-Sleep -Milliseconds 120 }
    }
}
if ($null -eq $samples) {
    # A single failed sample is usually a transient perf-counter reset.
    # Distinguish "counter set missing" (NA) from "no active engines" (0.0).
    try {
        $null = Get-Counter -ListSet 'GPU Engine' -ErrorAction Stop
        '0.0'
    } catch {
        'NA'
    }
    exit
}
$byEngine = @{}
foreach ($x in $samples) {
    # Group per adapter+engine type (luid_..._phys_N) so a hybrid iGPU + Arc A380 does not sum
    # utilization of different adapters; fall back to engine type only if the name pattern differs.
    if ($x.InstanceName -match '(luid_[^_]+_[^_]+_phys_\d+).*engtype_(.+)$') {
        $k = $Matches[1] + '|' + $Matches[2]
    } elseif ($x.InstanceName -match 'engtype_(.+)$') {
        $k = $Matches[1]
    } else { continue }
    $byEngine[$k] = [double]$byEngine[$k] + [double]$x.CookedValue
}
if ($byEngine.Count -gt 0) {
    $max = [double]($byEngine.Values | Measure-Object -Maximum).Maximum
    # always a dot decimal separator, independent of Windows locale
    if ($max -lt 0) { $max = 0 }
    if ($max -gt 100) { $max = 100 }
    [string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0:0.0}', $max)
} else {
    '0.0'
}
