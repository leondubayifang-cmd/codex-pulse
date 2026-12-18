using System;
using System.IO;
using System.Security;
using Microsoft.Win32;

namespace Pulse.Windows;

internal static class Settings
{
    const string Options = @"HKEY_CURRENT_USER\Software\CodexPulse";
    const string Run = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string Name = "CodexPulse";
    static string Command => "\"" + (Environment.ProcessPath ?? throw new InvalidOperationException()) + "\"";

    static object? Read(string path, string key)
    {
        try { return Registry.GetValue(path, key, null); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or SecurityException) { return null; }
    }

    public static bool Inline => Read(Options, "Inline") is not 0;
    public static string Theme => Read(Options, "Theme") switch { "light" => "light", "dark" => "dark", _ => "system" };
    public static bool AutoStart => Read(@"HKEY_CURRENT_USER\" + Run, Name) as string == Command;

    public static void SetInline(bool value) => Registry.SetValue(Options, "Inline", value ? 1 : 0);
    public static void SetTheme(string value) => Registry.SetValue(Options, "Theme", value);

    // Only called in response to the user's login item checkbox. Never edits Codex startup.
    public static void SetAutoStart(bool enabled)
    {
        using var key = Registry.CurrentUser.CreateSubKey(Run);
        if (enabled)
        {
            if (Command.Length > 260) throw new InvalidOperationException();
            key.SetValue(Name, Command);
        }
        else if (key.GetValue(Name) as string == Command) key.DeleteValue(Name, false);
    }
}
