using Microsoft.Win32.SafeHandles;
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace Pulse.Windows;

internal static class Native
{
    private const string Kernel = "kernel32.dll";

    [DllImport("user32.dll")]
    internal static extern nint GetForegroundWindow();

    [DllImport("user32.dll")]
    internal static extern uint GetWindowThreadProcessId(nint window, out int pid);

    [DllImport(Kernel)]
    private static extern SafeProcessHandle OpenProcess(uint access, bool inherit, int pid);

    internal static SafeProcessHandle OpenForQuery(int pid) =>
        OpenProcess(0x00101000 /* SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION */, false, pid);

    [DllImport(Kernel)]
    private static extern uint WaitForSingleObject(SafeProcessHandle process, uint milliseconds);

    internal static bool Alive(SafeProcessHandle process) => WaitForSingleObject(process, 0) == 258; // WAIT_TIMEOUT

    [DllImport(Kernel)]
    internal static extern bool GetProcessTimes(SafeProcessHandle process, out long created,
                                               out long exited, out long kernel, out long user);

    [DllImport(Kernel)]
    internal static extern bool ProcessIdToSessionId(int pid, out int session);

    [DllImport("advapi32.dll")]
    internal static extern bool OpenProcessToken(SafeProcessHandle process, int access, out SafeAccessTokenHandle token);

    [DllImport(Kernel, CharSet = CharSet.Unicode, ExactSpelling = true)]
    internal static extern int GetPackageFamilyName(SafeProcessHandle process, ref int size, StringBuilder value);

    [DllImport(Kernel, CharSet = CharSet.Unicode, ExactSpelling = true)]
    internal static extern int GetPackageFullName(SafeProcessHandle process, ref int size, StringBuilder value);

    [DllImport("kernelbase.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    internal static extern int GetStagedPackageOrigin(string fullName, out int origin);

    [DllImport(Kernel, CharSet = CharSet.Unicode, ExactSpelling = true)]
    internal static extern int GetPackagePathByFullName(string fullName, ref int size, StringBuilder value);

    [DllImport(Kernel, CharSet = CharSet.Unicode, ExactSpelling = true)]
    internal static extern bool QueryFullProcessImageNameW(SafeProcessHandle process, int flags,
                                                           StringBuilder image, ref int size);

    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("iphlpapi.dll")]
    private static extern uint GetExtendedTcpTable([Out] byte[]? table, ref int size,
                                                   bool ordered, int family, int tableClass, int reserved);

    internal static byte[] Listeners(bool ipv6)
    {
        const int OwnerPidListener = 3, InsufficientBuffer = 122;
        byte[]? table = null;
        int size = 0;
        for (int attempt = 0; attempt < 3; attempt++)
        {
            uint result = GetExtendedTcpTable(table, ref size, false, ipv6 ? 23 : 2, OwnerPidListener, 0);
            if (result == 0 && table != null && size >= 4 && size <= table.Length) return table;
            if (result != InsufficientBuffer || size is < 4 or > 4 * 1024 * 1024) break;
            table = new byte[size];
        }
        return []; // unavailable or racing table, fail closed
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern IntPtr CommandLineToArgvW(string commandLine, out int count);

    [DllImport(Kernel)]
    private static extern IntPtr LocalFree(IntPtr memory);

    // Ask local WMI about this verified desktop only. Use the Windows argv
    // tokenizer so a flag inside a quoted title or path cannot become a port.
    internal static string[] LaunchArgs(int pid)
    {
        var type = Type.GetTypeFromProgID("WbemScripting.SWbemLocator");
        if (type == null) return [];
        dynamic? locator = null, services = null, process = null, properties = null, property = null;
        try
        {
            locator = Activator.CreateInstance(type);
            if (locator == null) return [];
            const int useMaxWait = 0x80;
            services = locator.ConnectServer(".", @"root\cimv2", "", "", "", "", useMaxWait);
            process = services.Get($"Win32_Process.Handle='{pid}'");
            properties = process.Properties_;
            property = properties.Item("CommandLine");
            if (property.Value is not string line || line.Length is < 1 or > 32768) return [];
            var argv = CommandLineToArgvW(line, out int count);
            if (argv == IntPtr.Zero) return [];
            try
            {
                if (count is < 2 or > 4096) return [];
                var args = new string[count];
                for (int i = 0; i < count; i++)
                    args[i] = Marshal.PtrToStringUni(Marshal.ReadIntPtr(argv, i * IntPtr.Size)) ?? "";
                return args;
            }
            finally { LocalFree(argv); }
        }
        finally
        {
            foreach (object? item in new object?[] { property, properties, process, services, locator })
                if (item != null && Marshal.IsComObject(item)) Marshal.ReleaseComObject(item);
        }
    }
}
