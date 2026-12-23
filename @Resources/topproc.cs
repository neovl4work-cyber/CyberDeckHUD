using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Management;
using System.Text.RegularExpressions;

// CyberDeck HUD: fast top-process helper for tile hover.
// Usage: topproc.exe [cpu|gpu|net|all]
// Output lines: CPU|name|percent  RAM|name|bytes  IO|name|bytes/sec
//               GPU|name|percent  GMEM|name|bytes  NET|name|connections
static class TopProc
{
    static double D(object v)
    {
        if (v == null) return 0;
        try { return Convert.ToDouble(v, CultureInfo.InvariantCulture); } catch { return 0; }
    }

    static string N(double v) { return Math.Round(v).ToString("0", CultureInfo.InvariantCulture); }

    static Dictionary<int, string> ProcessNames()
    {
        var names = new Dictionary<int, string>();
        foreach (var pr in Process.GetProcesses())
        {
            try { names[pr.Id] = pr.ProcessName; } catch { }
        }
        return names;
    }

    static void DoCpu()
    {
        var skip = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
            "Memory Compression", "System", "Registry", "Secure System",
            "System Idle Process", "Idle", "vmmem", "vmmemWSL"
        };
        int self = Process.GetCurrentProcess().Id;
        int cores = Math.Max(1, Environment.ProcessorCount);
        string cpuName = null; double cpuVal = -1;
        string ramName = null; double ramVal = -1;
        string ioName = null; double ioVal = -1;

        using (var s = new ManagementObjectSearcher(
            "SELECT Name,IDProcess,PercentProcessorTime,WorkingSetPrivate,IODataBytesPersec FROM Win32_PerfFormattedData_PerfProc_Process"))
        {
            foreach (ManagementObject mo in s.Get())
            {
                var raw = (mo["Name"] ?? "").ToString().Trim();
                if (raw == "_Total" || raw == "Idle" || raw.StartsWith("_")) continue;
                int pid = 0;
                try { pid = Convert.ToInt32(mo["IDProcess"]); } catch { }
                if (pid == self) continue;
                var name = Regex.Replace(raw, @"#\d+$", "");
                if (skip.Contains(name)) continue;

                double c = D(mo["PercentProcessorTime"]) / cores;
                if (c > cpuVal) { cpuVal = c; cpuName = name; }
                double r = D(mo["WorkingSetPrivate"]);
                if (r > ramVal) { ramVal = r; ramName = name; }
                double io = D(mo["IODataBytesPersec"]);
                if (io > ioVal) { ioVal = io; ioName = name; }
            }
        }
        if (cpuName != null) Console.WriteLine("CPU|" + cpuName + "|" + N(cpuVal));
        if (ramName != null) Console.WriteLine("RAM|" + ramName + "|" + N(ramVal));
        if (ioName != null && ioVal > 0) Console.WriteLine("IO|" + ioName + "|" + N(ioVal));
    }

    static void DoGpu()
    {
        var names = ProcessNames();
        var gpuVal = new Dictionary<int, double>();
        using (var s = new ManagementObjectSearcher(
            "SELECT Name,UtilizationPercentage FROM Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine"))
        {
            foreach (ManagementObject mo in s.Get())
            {
                var n = (mo["Name"] ?? "").ToString();
                var m = Regex.Match(n, @"^pid_(\d+)_");
                int pid;
                if (!m.Success || !int.TryParse(m.Groups[1].Value, out pid) || pid <= 0) continue;
                double v; gpuVal.TryGetValue(pid, out v);
                gpuVal[pid] = v + D(mo["UtilizationPercentage"]);
            }
        }
        int bestPid = -1; double bestVal = -1;
        foreach (var kv in gpuVal) if (kv.Value > bestVal) { bestVal = kv.Value; bestPid = kv.Key; }
        if (bestPid > 0 && bestVal > 0.05)
        {
            string nm; if (!names.TryGetValue(bestPid, out nm)) nm = "pid " + bestPid;
            Console.WriteLine("GPU|" + nm + "|" + N(Math.Min(100, bestVal)));
        }

        var memVal = new Dictionary<int, double>();
        using (var s = new ManagementObjectSearcher(
            "SELECT Name,DedicatedUsage,SharedUsage FROM Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory"))
        {
            foreach (ManagementObject mo in s.Get())
            {
                var n = (mo["Name"] ?? "").ToString();
                var m = Regex.Match(n, @"^pid_(\d+)_");
                int pid;
                if (!m.Success || !int.TryParse(m.Groups[1].Value, out pid) || pid <= 0) continue;
                double v; memVal.TryGetValue(pid, out v);
                memVal[pid] = v + D(mo["DedicatedUsage"]) + D(mo["SharedUsage"]);
            }
        }
        bestPid = -1; bestVal = -1;
        foreach (var kv in memVal) if (kv.Value > bestVal) { bestVal = kv.Value; bestPid = kv.Key; }
        if (bestPid > 0 && bestVal > 0)
        {
            string nm; if (!names.TryGetValue(bestPid, out nm)) nm = "pid " + bestPid;
            Console.WriteLine("GMEM|" + nm + "|" + N(bestVal));
        }
    }

    static void DoNet()
    {
        var names = ProcessNames();
        var conns = new Dictionary<int, int>();
        try
        {
            var psi = new ProcessStartInfo("netstat.exe", "-ano -p tcp")
            {
                UseShellExecute = false,
                RedirectStandardOutput = true,
                CreateNoWindow = true
            };
            using (var p = Process.Start(psi))
            {
                string line;
                while ((line = p.StandardOutput.ReadLine()) != null)
                {
                    var m = Regex.Match(line, @"^\s*TCP\s+(\S+)\s+(\S+)\s+ESTABLISHED\s+(\d+)\s*$");
                    if (!m.Success) continue;
                    string remote = m.Groups[2].Value;
                    if (Regex.IsMatch(remote, @"^(127\.|0\.0\.0\.0:|\[::|\[::1\])")) continue;
                    int pid = int.Parse(m.Groups[3].Value);
                    int c; conns.TryGetValue(pid, out c);
                    conns[pid] = c + 1;
                }
            }
        }
        catch { }
        int bestPid = -1; int bestVal = 0;
        foreach (var kv in conns) if (kv.Value > bestVal) { bestVal = kv.Value; bestPid = kv.Key; }
        if (bestPid > 0 && bestVal > 0)
        {
            string nm;
            if (!names.TryGetValue(bestPid, out nm))
            {
                try { using (var pr = Process.GetProcessById(bestPid)) nm = pr.ProcessName; }
                catch { nm = "pid " + bestPid; }
            }
            Console.WriteLine("NET|" + nm + "|" + bestVal.ToString(CultureInfo.InvariantCulture));
        }
    }

    static void Main(string[] args)
    {
        string group = args.Length > 0 ? args[0].ToLowerInvariant() : "all";
        bool all = group == "all";
        if (all || group == "cpu") DoCpu();
        if (all || group == "gpu") DoGpu();
        if (all || group == "net") DoNet();
    }
}
