using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;

[assembly: AssemblyTitle("ATP Setup")]
[assembly: AssemblyProduct("ATP")]

internal static class Installer
{
    private static int Main()
    {
        try
        {
            var local = Environment.GetEnvironmentVariable("LOCALAPPDATA");
            var installation = Path.Combine(local, "ATP-Open", "1.0.0");
            var executable = Path.Combine(installation, "ATP.exe");
            Directory.CreateDirectory(installation);
            using (File.Open(Path.Combine(installation, "setup.lock"), FileMode.OpenOrCreate,
                             FileAccess.ReadWrite, FileShare.None))
            {
                if (NeedsInstallation(executable))
                    Install(installation);
            }
            Process.Start(new ProcessStartInfo(executable) { WorkingDirectory = installation });
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine("ATP setup failed: " + error.Message);
            if (!Console.IsInputRedirected)
            {
                Console.WriteLine("Press Enter to close.");
                Console.ReadLine();
            }
            return 1;
        }
    }

    private static bool NeedsInstallation(string executable)
    {
        if (!File.Exists(executable))
            return true;
        var info = FileVersionInfo.GetVersionInfo(executable);
        if (info.ProductName != "ATP")
            throw new InvalidDataException("The installation folder already contains a different program.");
        var installed = new Version(info.FileMajorPart, info.FileMinorPart, info.FileBuildPart, info.FilePrivatePart);
        return installed < Assembly.GetExecutingAssembly().GetName().Version;
    }

    private static void Install(string installation)
    {
        var sources = Path.Combine(installation, "source");
        var prefix = Path.GetFullPath(sources) + Path.DirectorySeparatorChar;
        Directory.CreateDirectory(sources);
        using (var payload = Assembly.GetExecutingAssembly().GetManifestResourceStream("ATP.Source.zip"))
        using (var zip = new ZipArchive(payload, ZipArchiveMode.Read))
        {
            foreach (var entry in zip.Entries)
            {
                if (entry.Name.Length == 0)
                    continue;
                var target = Path.GetFullPath(Path.Combine(sources, entry.FullName));
                if (!target.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException("Unexpected path in the source archive.");
                Directory.CreateDirectory(Path.GetDirectoryName(target));
                entry.ExtractToFile(target, true);
            }
        }

        var powershell = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
        var script = Path.Combine(sources, "tools", "public-install.ps1");
        var arguments = "-NoProfile -ExecutionPolicy Bypass -File \"" + script + "\"";
        var start = new ProcessStartInfo(powershell, arguments) {
            WorkingDirectory = sources,
            UseShellExecute = false
        };
        start.EnvironmentVariables.Remove("PSModulePath");
        using (var child = Process.Start(start))
        {
            child.WaitForExit();
            if (child.ExitCode != 0)
                throw new InvalidOperationException("See the installation output above for details.");
        }
    }
}
