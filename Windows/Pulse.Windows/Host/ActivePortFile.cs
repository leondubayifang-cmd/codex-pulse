using Pulse.Core;
using System;
using System.Collections.Generic;
using System.IO;

namespace Pulse.Windows;

/// Electron can request an ephemeral port explicitly. Never infer that choice
/// from a profile file alone. The same process must also own the returned port.
internal static class ActivePortFile
{
    internal static int? Find(string? profile, long processStart) =>
        Find(profile, processStart,
             Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData, Environment.SpecialFolderOption.DoNotVerify),
             Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData, Environment.SpecialFolderOption.DoNotVerify));

    internal static int? Find(string? profile, long processStart, string roaming, string local)
    {
        int? matched = null;
        foreach (string location in Profiles(profile, roaming, local))
        {
            int? port = Read(location, processStart);
            if (!port.HasValue) continue;
            if (matched.HasValue && matched != port) return null;
            matched = port;
        }
        return matched;
    }

    private static IEnumerable<string> Profiles(string? profile, string roaming, string local)
    {
        if (profile != null)
        {
            yield return profile;
            string normalized = profile.Replace('/', '\\');
            if (DesktopPolicy.Mirror(normalized, roaming, local) is { } mirror) yield return mirror;
            yield break;
        }
        // Integrated ChatGPT uses a separate Electron profile for the Codex work area.
        foreach (string name in new[] { "Codex", "ChatGPT", @"Codex\web\Codex" })
        {
            string directory = Path.Combine(roaming, name);
            yield return directory;
            if (DesktopPolicy.Mirror(directory, roaming, local) is { } mirror) yield return mirror;
        }
    }

    private static int? Read(string profile, long processStart)
    {
        // Only local drive paths. Decline UNC/device paths, streams and junctions.
        if (profile.Length < 3 || !char.IsAsciiLetter(profile[0]) || profile[1] != ':' ||
            profile[2] is not ('\\' or '/') || profile.AsSpan(2).Contains(':') ||
            new DriveInfo(profile[..3]).DriveType != DriveType.Fixed) return null;

        string path = Path.Combine(Path.GetFullPath(profile), "DevToolsActivePort");
        try
        {
            string parent = path[..3];
            foreach (var part in Path.GetDirectoryName(path)![3..].Split('\\', StringSplitOptions.RemoveEmptyEntries))
            {
                parent = Path.Combine(parent, part);
                if ((File.GetAttributes(parent) & FileAttributes.ReparsePoint) != 0) return null;
            }
            var file = new FileInfo(path);
            if (!file.Exists || (file.Attributes & FileAttributes.ReparsePoint) != 0 ||
                file.LastWriteTimeUtc.ToFileTimeUtc() < processStart || file.Length is < 5 or > 4096) return null;

            // Read just the first line. The browser ID below it is not needed.
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1);
            Span<byte> line = stackalloc byte[7];
            for (int i = 0; i < line.Length; i++)
            {
                int c = stream.ReadByte();
                if (c < 0) return null;
                line[i] = (byte)c;
                if (c == '\n') return DesktopPolicy.ActivePort(line[..(i + 1)]);
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        return null;
    }
}
