using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security;
using System.Text;
using Pulse.Core;

namespace Pulse.Windows;

// Only the explicit setup action calls this. Passive discovery has no launch capability.
internal static class StoreLauncher
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int FindPackagesByPackageFamily(string family, uint filter, ref uint count,
        [Out] IntPtr[] names, ref uint length, IntPtr buffer, IntPtr properties);

    [ComImport, Guid("2E941141-7F97-4756-BA1D-9DECDE894A3D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IApplicationActivationManager
    {
        [PreserveSig]
        int ActivateApplication([MarshalAs(UnmanagedType.LPWStr)] string appId,
            [MarshalAs(UnmanagedType.LPWStr)] string arguments, uint options, out uint pid);
    }

    // Ask Windows for one registered main package. Ambiguity, sideloads and missing
    // packages are all failures. Never resolve a command through PATH or the shell.
    private static bool HasStorePackage()
    {
        const uint Head = 0x10;
        uint count = 1, length = 256;
        var names = new IntPtr[1];
        var buffer = Marshal.AllocHGlobal((int)length * sizeof(char));
        try
        {
            return FindPackagesByPackageFamily(DesktopPolicy.PackageFamily, Head, ref count, names,
                       ref length, buffer, IntPtr.Zero) == 0 && count == 1 &&
                   Marshal.PtrToStringUni(names[0]) is string full &&
                   Native.GetStagedPackageOrigin(full, out int origin) == 0 && origin == DesktopPolicy.Store;
        }
        finally { Marshal.FreeHGlobal(buffer); }
    }

    internal static SetupResult Check()
    {
        try
        {
            if (!HasStorePackage()) return SetupResult.StoreUnavailable;
            if (!Native.ProcessIdToSessionId(Environment.ProcessId, out int ownSession)) return SetupResult.Failed;
            foreach (string name in new[] { "ChatGPT", "Codex" })
            {
                var processes = Process.GetProcessesByName(name);
                try
                {
                    foreach (var item in processes)
                    {
                        if (!Native.ProcessIdToSessionId(item.Id, out int session)) return SetupResult.Failed;
                        if (session != ownSession) continue;
                        using var process = Native.OpenForQuery(item.Id);
                        int size = 32768;
                        var path = new StringBuilder(size);
                        if (process.IsInvalid || !Native.QueryFullProcessImageNameW(process, 0, path, ref size))
                            return SetupResult.Failed;
                        if (DesktopPolicy.LooksLikeDesktop(path.ToString())) return SetupResult.Running;
                    }
                }
                finally { foreach (var p in processes) p.Dispose(); }
            }
            return SetupResult.Ready;
        }
        catch (Exception e) when (e is Win32Exception or InvalidOperationException or SecurityException
            or UnauthorizedAccessException or EntryPointNotFoundException or ExternalException)
        {
            return SetupResult.Failed;
        }
    }

    internal static bool Activate(string id, string arguments)
    {
        try
        {
            var clsid = new Guid("45BA127D-10A8-46EA-8AB7-56EA9078943C");
            var type = Type.GetTypeFromCLSID(clsid, throwOnError: true)!;
            if (Activator.CreateInstance(type) is not IApplicationActivationManager manager) return false;
            // A successful activation is not a connection. WindowsDesktop verifies it independently.
            try { return manager.ActivateApplication(id, arguments, 0, out uint pid) == 0 && pid != 0; }
            finally { Marshal.ReleaseComObject(manager); }
        }
        catch (Exception e) when (e is ExternalException or UnauthorizedAccessException or TypeLoadException
            or System.Reflection.TargetInvocationException or SecurityException or InvalidCastException)
        {
            return false;
        }
    }
}
