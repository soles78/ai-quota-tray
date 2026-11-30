// hiddenrun.exe - 명령을 "보이지 않는 별도 바탕화면(AIQuotaHidden)"에서 실행하는 작은 실행기.
// 조회용 CLI(claude·agy·codex)가 다시 띄우는 손자 프로세스(MCP 서버·훅·git 등)가 콘솔 창을 만들어도
// 그 창은 사용자 화면이 아닌 숨은 바탕화면에 생기므로 게임·전체 화면 앱 위로 튀어나오지 않는다.
// 사용법: hiddenrun.exe <실행파일> [인수...]   (표준 입출력은 그대로 이어지고, 종료 코드도 그대로 돌려준다)
// 실행기가 끝나거나 강제 종료되면 작업 개체(Job)로 묶인 자식·손자 프로세스도 함께 정리된다.
using System;
using System.Runtime.InteropServices;
using System.Text;

static class HiddenRun
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct STARTUPINFO
    {
        public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }
    [StructLayout(LayoutKind.Sequential)]
    struct BASIC_LIMIT
    {
        public long PerProcessUserTimeLimit, PerJobUserTimeLimit; public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize; public uint ActiveProcessLimit;
        public UIntPtr Affinity; public uint PriorityClass, SchedulingClass;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct IO_COUNTERS { public ulong a, b, c, d, e, f; }
    [StructLayout(LayoutKind.Sequential)]
    struct EXTENDED_LIMIT
    {
        public BASIC_LIMIT Basic; public IO_COUNTERS Io;
        public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CreateDesktop(string name, IntPtr dev, IntPtr dm, int flags, uint access, IntPtr sa);
    [DllImport("user32.dll")] static extern bool CloseDesktop(IntPtr h);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool CreateProcess(string app, StringBuilder cmd, IntPtr pa, IntPtr ta, bool inherit, uint flags,
        IntPtr env, string cwd, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
    [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int n);
    [DllImport("kernel32.dll")] static extern bool SetHandleInformation(IntPtr h, uint mask, uint flags);
    [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h, uint ms);
    [DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(IntPtr h, out uint code);
    [DllImport("kernel32.dll")] static extern uint ResumeThread(IntPtr h);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr sa, string name);
    [DllImport("kernel32.dll")] static extern bool SetInformationJobObject(IntPtr job, int cls, ref EXTENDED_LIMIT info, int len);
    [DllImport("kernel32.dll")] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr proc);

    const string DesktopName = "AIQuotaHidden";

    static int Main()
    {
        // 자기 실행 파일 이름을 뺀 나머지 명령줄을 그대로 넘긴다(따옴표·인수 보존)
        string cl = Environment.CommandLine.TrimStart();
        int cut = cl.StartsWith("\"") ? cl.IndexOf('"', 1) + 1 : cl.IndexOf(' ');
        string rest = cut <= 0 || cut >= cl.Length ? "" : cl.Substring(cut).TrimStart();
        if (rest.Length == 0) return 2;

        IntPtr desk = CreateDesktop(DesktopName, IntPtr.Zero, IntPtr.Zero, 0, 0x10000000 /*GENERIC_ALL*/, IntPtr.Zero);
        var si = new STARTUPINFO();
        si.cb = Marshal.SizeOf(typeof(STARTUPINFO));
        if (desk != IntPtr.Zero) si.lpDesktop = DesktopName;   // 실패하면 그냥 숨김 실행으로 진행
        si.dwFlags = 0x100 /*STARTF_USESTDHANDLES*/ | 0x1 /*STARTF_USESHOWWINDOW*/;
        si.wShowWindow = 0; // SW_HIDE
        si.hStdInput = GetStdHandle(-10); si.hStdOutput = GetStdHandle(-11); si.hStdError = GetStdHandle(-12);
        foreach (var h in new[] { si.hStdInput, si.hStdOutput, si.hStdError })
            if (h != IntPtr.Zero && h != new IntPtr(-1)) SetHandleInformation(h, 1, 1);

        IntPtr job = CreateJobObject(IntPtr.Zero, null);
        if (job != IntPtr.Zero)
        {
            var lim = new EXTENDED_LIMIT();
            lim.Basic.LimitFlags = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
            SetInformationJobObject(job, 9, ref lim, Marshal.SizeOf(typeof(EXTENDED_LIMIT)));
        }

        PROCESS_INFORMATION pi;
        // CREATE_SUSPENDED | CREATE_NO_WINDOW | BELOW_NORMAL_PRIORITY_CLASS(게임 중 끊김 줄이기)
        uint flags = 0x4 | 0x08000000 | 0x4000;
        if (!CreateProcess(null, new StringBuilder(rest), IntPtr.Zero, IntPtr.Zero, true, flags, IntPtr.Zero, null, ref si, out pi))
        {
            if (desk != IntPtr.Zero) CloseDesktop(desk);
            return 9009;
        }
        if (job != IntPtr.Zero) AssignProcessToJobObject(job, pi.hProcess);
        ResumeThread(pi.hThread);
        CloseHandle(pi.hThread);
        WaitForSingleObject(pi.hProcess, 0xFFFFFFFF);
        uint code; GetExitCodeProcess(pi.hProcess, out code);
        CloseHandle(pi.hProcess);
        if (job != IntPtr.Zero) CloseHandle(job);   // 남은 손자 프로세스(MCP 서버 등) 정리
        if (desk != IntPtr.Zero) CloseDesktop(desk);
        return (int)code;
    }
}
