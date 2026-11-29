# quiet_start.ps1: Start-Quiet starts a program so it cannot disturb the user: no console window (CREATE_NO_WINDOW),
# below-normal (or -Idle) priority, output to files, and with -Desktop <name> on a separate, invisible desktop, where
# none of its windows (nor its children's) can take the user's focus. Without -Desktop, Godot still took the focus at
# times even with display/window/size/no_focus (2026-11-29, tools\focus_watch.ps1). tools\bg_run.ps1 uses it.
# Dot-source it:  . "$PSScriptRoot\quiet_start.ps1"
#   $p = Start-Quiet -FilePath <exe> -ArgumentList <string[] or string> [-WorkingDirectory d] [-StdOut f] [-StdErr f]
#        [-Idle] [-Desktop fm3bg]
# Returns a System.Diagnostics.Process.
if (-not ('Quiet.Launcher' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
namespace Quiet {
public static class Launcher {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct STARTUPINFO { public int cb; public string lpReserved, lpDesktop, lpTitle; public int dwX, dwY, dwXSize, dwYSize,
        dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags; public short wShowWindow, cbReserved2; public IntPtr lpReserved2,
        hStdInput, hStdOutput, hStdError; }
    [StructLayout(LayoutKind.Sequential)]
    struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }
    [StructLayout(LayoutKind.Sequential)]
    struct SECURITY_ATTRIBUTES { public int nLength; public IntPtr lpSecurityDescriptor; public bool bInheritHandle; }
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool CreateProcessW(string app, System.Text.StringBuilder cmd, IntPtr pa, IntPtr ta, bool inherit, uint flags,
        IntPtr env, string dir, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern IntPtr CreateFileW(string name, uint access, uint share, ref SECURITY_ATTRIBUTES sa, uint disp, uint attrs, IntPtr tmpl);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern IntPtr CreateDesktopW(string name, IntPtr device, IntPtr devmode, uint flags, uint access, IntPtr sa);
    static IntPtr desktop = IntPtr.Zero;
    // A desktop of this window station the user never sees: windows there cannot take the user's focus. Kept open
    // for the life of this PowerShell (a desktop lives while a handle or a process on it remains).
    public static string EnsureDesktop(string name) {
        if (desktop == IntPtr.Zero) {
            desktop = CreateDesktopW(name, IntPtr.Zero, IntPtr.Zero, 0, 0x10000000 /* GENERIC_ALL */, IntPtr.Zero);
            if (desktop == IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        }
        return "WinSta0\\" + name;
    }
    const uint CREATE_NO_WINDOW = 0x08000000, BELOW_NORMAL = 0x4000, IDLE = 0x40;
    const int STARTF_USESTDHANDLES = 0x100;
    static IntPtr Open(string path) {
        if (string.IsNullOrEmpty(path)) return IntPtr.Zero;
        var sa = new SECURITY_ATTRIBUTES { nLength = Marshal.SizeOf(typeof(SECURITY_ATTRIBUTES)), bInheritHandle = true };
        // GENERIC_WRITE, share read/write, CREATE_ALWAYS
        IntPtr h = CreateFileW(path, 0x40000000, 3, ref sa, 2, 0x80, IntPtr.Zero);
        if (h == new IntPtr(-1)) throw new IOException("cannot open " + path);
        return h;
    }
    public static int Start(string exe, string args, string dir, string stdout, string stderr, bool idle, string desk) {
        var si = new STARTUPINFO { cb = Marshal.SizeOf(typeof(STARTUPINFO)) };
        if (!string.IsNullOrEmpty(desk)) si.lpDesktop = EnsureDesktop(desk);
        IntPtr o = Open(stdout), e = Open(stderr);
        bool redirect = o != IntPtr.Zero || e != IntPtr.Zero;
        if (redirect) { si.dwFlags = STARTF_USESTDHANDLES; si.hStdOutput = o; si.hStdError = e != IntPtr.Zero ? e : o; }
        var cmd = new System.Text.StringBuilder("\"" + exe + "\" " + args);
        PROCESS_INFORMATION pi;
        bool ok = CreateProcessW(exe, cmd, IntPtr.Zero, IntPtr.Zero, redirect, CREATE_NO_WINDOW | (idle ? IDLE : BELOW_NORMAL),
            IntPtr.Zero, dir, ref si, out pi);
        int err = Marshal.GetLastWin32Error();
        if (o != IntPtr.Zero) CloseHandle(o);
        if (e != IntPtr.Zero) CloseHandle(e);
        if (!ok) throw new System.ComponentModel.Win32Exception(err);
        CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
        return pi.dwProcessId;
    }
}
}
'@
}

function Start-Quiet {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [object]$ArgumentList = @(),
        [string]$WorkingDirectory = (Get-Location).Path,
        [string]$StdOut = '',
        [string]$StdErr = '',
        [switch]$Idle,
        [string]$Desktop = ''
    )
    # (arguments are joined as given: quote those with spaces yourself, as for Start-Process)
    $a = if ($ArgumentList -is [array]) { $ArgumentList -join ' ' } else { [string]$ArgumentList }
    $exe = (Resolve-Path $FilePath).Path
    $procId = [Quiet.Launcher]::Start($exe, $a, $WorkingDirectory, $StdOut, $StdErr, [bool]$Idle, $Desktop)
    $proc = Get-Process -Id $procId
    [void]$proc.Handle  # (held from now on, so ExitCode is still readable after it exits)
    $proc
}
