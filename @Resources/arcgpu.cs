using System;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Threading;
using Microsoft.Win32;

// CyberDeck HUD helper: reads Intel Arc telemetry via IGCL (ControlLib.dll)
// Output: temp|clkCur|clkMax|pwr|pwrLimit|fanPct|fanRpm|vramMB|name  (empty field if unsupported)
// VRAM total and adapter name are read from the display-adapter registry key (e.g. Intel Arc A380 = 6144 MB).
static class ArcGpu {
    const string DLL = "ControlLib.dll";
    const int CTL_FAN_COUNT = 5, CTL_MAX_DEVICE_NAME_LEN = 100, CTL_MAX_RESERVED_SIZE = 108;

    [DllImport(DLL, CallingConvention = CallingConvention.Cdecl)] static extern int ctlInit(ref ctl_init_args_t p, ref IntPtr h);
    [DllImport(DLL, CallingConvention = CallingConvention.Cdecl)] static extern int ctlClose(IntPtr h);
    [DllImport(DLL, CallingConvention = CallingConvention.Cdecl)] static extern int ctlEnumerateDevices(IntPtr h, ref uint count, [Out] IntPtr[] devices);
    [DllImport(DLL, CallingConvention = CallingConvention.Cdecl)] static extern int ctlGetDeviceProperties(IntPtr dev, ref ctl_device_adapter_properties_t p);
    [DllImport(DLL, CallingConvention = CallingConvention.Cdecl)] static extern int ctlPowerTelemetryGet(IntPtr dev, ref ctl_power_telemetry_t t);
    [DllImport(DLL, CallingConvention = CallingConvention.Cdecl)] static extern int ctlOverclockPowerLimitGet(IntPtr dev, out double mw);
    [DllImport(DLL, CallingConvention = CallingConvention.Cdecl)] static extern int ctlEnumFans(IntPtr dev, ref uint count, [Out] IntPtr[] fans);
    [DllImport(DLL, CallingConvention = CallingConvention.Cdecl)] static extern int ctlFanGetState(IntPtr fan, int units, out int speed);
    [DllImport(DLL, CallingConvention = CallingConvention.Cdecl)] static extern int ctlFanGetProperties(IntPtr fan, ref ctl_fan_properties_t p);

    [StructLayout(LayoutKind.Sequential)] struct ctl_init_args_t { public uint Size; public byte Version; public uint AppVersion; public uint flags; public uint SupportedVersion; [MarshalAs(UnmanagedType.ByValArray, SizeConst=16)] public byte[] ApplicationUID; }
    [StructLayout(LayoutKind.Sequential)] struct ctl_firmware_version_t { public ulong a,b,c; }
    [StructLayout(LayoutKind.Sequential)] struct ctl_adapter_bdf_t { public byte bus, device, function; }
    [StructLayout(LayoutKind.Sequential)] struct ctl_device_adapter_properties_t {
        public uint Size; public byte Version; public IntPtr pDeviceID; public uint device_id_size; public uint device_type; public uint supported_subfunction_flags; public ulong driver_version; public ctl_firmware_version_t firmware_version; public uint pci_vendor_id; public uint pci_device_id; public uint rev_id; public uint num_eus_per_sub_slice; public uint num_sub_slices_per_slice; public uint num_slices;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=CTL_MAX_DEVICE_NAME_LEN)] public string name;
        public uint graphics_adapter_properties; public uint Frequency; public ushort pci_subsys_id; public ushort pci_subsys_vendor_id; public ctl_adapter_bdf_t adapter_bdf; public uint num_xe_cores;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst=CTL_MAX_RESERVED_SIZE)] public byte[] reserved;
    }
    [StructLayout(LayoutKind.Explicit)] struct ctl_data_value_t { [FieldOffset(0)] public sbyte data8; [FieldOffset(0)] public byte datau8; [FieldOffset(0)] public short data16; [FieldOffset(0)] public ushort datau16; [FieldOffset(0)] public int data32; [FieldOffset(0)] public uint datau32; [FieldOffset(0)] public long data64; [FieldOffset(0)] public ulong datau64; [FieldOffset(0)] public float datafloat; [FieldOffset(0)] public double datadouble; }
    [StructLayout(LayoutKind.Sequential)] struct ctl_oc_telemetry_item_t { public byte bSupported; public uint units; public uint type; public ctl_data_value_t value; }
    [StructLayout(LayoutKind.Sequential)] struct ctl_psu_info_t { public byte bSupported; public uint psuType; public ctl_oc_telemetry_item_t energyCounter; public ctl_oc_telemetry_item_t voltage; }
    [StructLayout(LayoutKind.Sequential)] struct ctl_power_telemetry_t {
        public uint Size; public byte Version;
        public ctl_oc_telemetry_item_t timeStamp, gpuEnergyCounter, gpuVoltage, gpuCurrentClockFrequency, gpuCurrentTemperature, globalActivityCounter, renderComputeActivityCounter, mediaActivityCounter;
        public byte gpuPowerLimited, gpuTemperatureLimited, gpuCurrentLimited, gpuVoltageLimited, gpuUtilizationLimited;
        public ctl_oc_telemetry_item_t vramEnergyCounter, vramVoltage, vramCurrentClockFrequency, vramCurrentEffectiveFrequency, vramReadBandwidthCounter, vramWriteBandwidthCounter, vramCurrentTemperature;
        public byte vramPowerLimited, vramTemperatureLimited, vramCurrentLimited, vramVoltageLimited, vramUtilizationLimited;
        public ctl_oc_telemetry_item_t totalCardEnergyCounter;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst=CTL_FAN_COUNT)] public ctl_psu_info_t[] psu;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst=CTL_FAN_COUNT)] public ctl_oc_telemetry_item_t[] fanSpeed;
        public ctl_oc_telemetry_item_t gpuVrTemp, vramVrTemp, saVrTemp, gpuEffectiveClock, gpuOverVoltagePercent, gpuPowerPercent, gpuTemperaturePercent, vramReadBandwidth, vramWriteBandwidth;
    }
    [StructLayout(LayoutKind.Sequential)] struct ctl_fan_properties_t { public uint Size; public byte Version; public byte canControl; public uint supportedModes; public uint supportedUnits; public int maxRPM; public int maxPoints; }

    static double Val(ctl_oc_telemetry_item_t it) {
        if (it.bSupported == 0) return double.NaN;
        switch (it.type) {
            case 0: return it.value.data8; case 1: return it.value.datau8; case 2: return it.value.data16; case 3: return it.value.datau16;
            case 4: return it.value.data32; case 5: return it.value.datau32; case 6: return it.value.data64; case 7: return it.value.datau64;
            case 8: return it.value.datafloat; case 9: return it.value.datadouble; default: return double.NaN;
        }
    }
    static ctl_power_telemetry_t NewTel() {
        return new ctl_power_telemetry_t { Size=(uint)Marshal.SizeOf(typeof(ctl_power_telemetry_t)), Version=1, psu=new ctl_psu_info_t[CTL_FAN_COUNT], fanSpeed=new ctl_oc_telemetry_item_t[CTL_FAN_COUNT] };
    }
    static string F(double v, string fmt) {
        if (double.IsNaN(v) || double.IsInfinity(v)) return "";
        return v.ToString(fmt, CultureInfo.InvariantCulture);
    }

    // Pick the Arc adapter (e.g. "Intel(R) Arc(TM) A380 Graphics") and its dedicated VRAM size.
    static void FindRegistryAdapter(string hint, out string desc, out long vramBytes) {
        desc = ""; vramBytes = 0;
        try {
            string basePath = @"SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}";
            using (RegistryKey baseKey = Registry.LocalMachine.OpenSubKey(basePath)) {
                if (baseKey == null) return;
                int best = int.MinValue;
                foreach (string sub in baseKey.GetSubKeyNames()) {
                    if (sub.Length != 4) continue;
                    bool digits = true;
                    for (int i = 0; i < sub.Length; i++) { char ch = sub[i]; if (ch < '0' || ch > '9') { digits = false; break; } }
                    if (!digits) continue;
                    using (RegistryKey k = baseKey.OpenSubKey(sub)) {
                        if (k == null) continue;
                        string d = "";
                        try { d = (k.GetValue("DriverDesc") as string) ?? ""; } catch {}
                        long v = 0;
                        try {
                            object o = k.GetValue("HardwareInformation.qwMemorySize");
                            if (o is long) v = (long)o;
                            else if (o is int) v = (uint)(int)o;
                            else if (o is byte[]) { byte[] bb = (byte[])o; if (bb.Length >= 8) v = BitConverter.ToInt64(bb, 0); }
                        } catch {}
                        string dl = d.ToLowerInvariant();
                        int score = 0;
                        if (dl.IndexOf("arc") >= 0) score += 100;
                        if (dl.IndexOf("intel") >= 0) score += 20;
                        if (v > 0) score += 5;
                        if (!string.IsNullOrEmpty(hint)) {
                            string h = hint.ToLowerInvariant().Replace("(r)", "").Replace("(tm)", "");
                            string dn = dl.Replace("(r)", "").Replace("(tm)", "");
                            foreach (string tok in h.Split(new char[] { ' ' }, StringSplitOptions.RemoveEmptyEntries)) {
                                if (tok.Length >= 3 && dn.IndexOf(tok) >= 0) score += 8;
                            }
                        }
                        if (score > best) { best = score; desc = d; vramBytes = v; }
                    }
                }
            }
        } catch {}
    }

    static int Main() {
        try {
            var init = new ctl_init_args_t { Size=(uint)Marshal.SizeOf(typeof(ctl_init_args_t)), Version=0, AppVersion=0x10001, flags=1, ApplicationUID=new byte[16] };
            IntPtr api = IntPtr.Zero;
            if (ctlInit(ref init, ref api) != 0 || api == IntPtr.Zero) return 1;
            try {
                uint n=0;
                if (ctlEnumerateDevices(api, ref n, null) != 0 || n == 0) return 2;
                var devs = new IntPtr[n];
                if (ctlEnumerateDevices(api, ref n, devs) != 0) return 2;
                IntPtr dev = IntPtr.Zero;
                uint clkMax = 0;
                string devName = "";
                int bestScore = -1;
                for (int i = 0; i < n; i++) {
                    var p = new ctl_device_adapter_properties_t { Size=(uint)Marshal.SizeOf(typeof(ctl_device_adapter_properties_t)), Version=2, reserved=new byte[CTL_MAX_RESERVED_SIZE] };
                    bool ok = ctlGetDeviceProperties(devs[i], ref p) == 0;
                    string nm = (ok && p.name != null) ? p.name.Trim() : "";
                    int score = 1;
                    if (ok) {
                        string nl = nm.ToLowerInvariant();
                        if (nl.IndexOf("arc") >= 0) score += 6;
                        if (p.device_type == 1) score += 2;
                        if (p.pci_vendor_id == 0x8086) score += 1;
                    }
                    if (score > bestScore) {
                        bestScore = score; dev = devs[i];
                        clkMax = ok ? p.Frequency : 0;
                        devName = nm;
                    }
                }
                if (dev == IntPtr.Zero) { dev = devs[0]; clkMax = 0; }
                if (dev == IntPtr.Zero) return 3;

                string regName = "";
                long vramBytes = 0;
                FindRegistryAdapter(devName, out regName, out vramBytes);
                string name = !string.IsNullOrEmpty(regName) ? regName : devName;
                name = name.Replace("|", " ");

                var t1 = NewTel();
                if (ctlPowerTelemetryGet(dev, ref t1) != 0) return 4;
                double time1 = Val(t1.timeStamp);
                double e1 = Val(t1.totalCardEnergyCounter);
                if (double.IsNaN(e1)) e1 = Val(t1.gpuEnergyCounter);
                double temp = Val(t1.gpuCurrentTemperature);
                double clk = Val(t1.gpuCurrentClockFrequency);

                double fanPct = double.NaN, fanRpm = double.NaN;
                for (int i = 0; i < t1.fanSpeed.Length; i++) {
                    var fs = t1.fanSpeed[i];
                    if (fs.bSupported == 0) continue;
                    double fv = Val(fs);
                    if (double.IsNaN(fv)) continue;
                    if (fs.units == 11 && double.IsNaN(fanPct)) fanPct = fv;
                    else if (fs.units == 9 && double.IsNaN(fanRpm)) fanRpm = fv;
                }

                double plimW = double.NaN;
                double mw;
                if (ctlOverclockPowerLimitGet(dev, out mw) == 0 && mw > 0) plimW = mw / 1000.0;

                // Power from energy counter: sample over 350 ms
                double pwr = double.NaN;
                if (!double.IsNaN(e1) && !double.IsNaN(time1)) {
                    Thread.Sleep(350);
                    var t2 = NewTel();
                    if (ctlPowerTelemetryGet(dev, ref t2) == 0) {
                        double time2 = Val(t2.timeStamp);
                        double e2 = Val(t2.totalCardEnergyCounter);
                        if (double.IsNaN(e2)) e2 = Val(t2.gpuEnergyCounter);
                        double dt = time2 - time1, de = e2 - e1;
                        if (!double.IsNaN(dt) && !double.IsNaN(de) && dt > 0 && de >= 0) {
                            double w = de / dt;
                            if (w >= 0 && w <= 2000) pwr = w;
                        }
                    }
                }
                // Fallback for cards where energy counters are unavailable (e.g. some Arc A380 states)
                if (double.IsNaN(pwr)) {
                    double pct = Val(t1.gpuPowerPercent);
                    if (!double.IsNaN(pct) && pct >= 0 && pct <= 100 && !double.IsNaN(plimW)) pwr = plimW * pct / 100.0;
                }

                // Fan fallback via legacy fan API (RPM; convert to % when maxRPM is reported)
                if (double.IsNaN(fanPct) || double.IsNaN(fanRpm)) {
                    uint fn = 0;
                    if (ctlEnumFans(dev, ref fn, null) == 0 && fn > 0 && fn < 16) {
                        var fans = new IntPtr[fn];
                        if (ctlEnumFans(dev, ref fn, fans) == 0) {
                            for (int fi = 0; fi < fn; fi++) {
                                int sp = -1;
                                if (double.IsNaN(fanPct) && ctlFanGetState(fans[fi], 1, out sp) == 0 && sp >= 0 && sp <= 100) fanPct = sp;
                                sp = -1;
                                if (ctlFanGetState(fans[fi], 0, out sp) == 0 && sp >= 0) {
                                    if (double.IsNaN(fanRpm)) fanRpm = sp;
                                    var fp = new ctl_fan_properties_t { Size=(uint)Marshal.SizeOf(typeof(ctl_fan_properties_t)), Version=0 };
                                    if (double.IsNaN(fanPct) && ctlFanGetProperties(fans[fi], ref fp) == 0 && fp.maxRPM > 0) fanPct = 100.0 * sp / fp.maxRPM;
                                }
                                if (!double.IsNaN(fanPct) || !double.IsNaN(fanRpm)) break;
                            }
                        }
                    }
                }

                long vramMB = vramBytes > 0 ? vramBytes / (1024L * 1024L) : 0;
                Console.WriteLine(
                    F(temp, "0.#") + "|" +
                    F(clk, "0") + "|" +
                    (clkMax > 0 ? clkMax.ToString(CultureInfo.InvariantCulture) : "") + "|" +
                    F(pwr, "0.0") + "|" +
                    F(plimW, "0.#") + "|" +
                    F(fanPct, "0") + "|" +
                    F(fanRpm, "0") + "|" +
                    (vramMB > 0 ? vramMB.ToString(CultureInfo.InvariantCulture) : "") + "|" +
                    name);
                return 0;
            } finally { try { ctlClose(api); } catch {} }
        } catch { return 9; }
    }
}
