#Requires AutoHotkey v2.0
#SingleInstance Off
#WinActivateForce
Persistent
; BossKey 端到端测试。
;   AutoHotkey64.exe /ErrorStdOut tests\TestHarness.ahk [BossKey.ahk | BossKey.exe]
; 不带参数时测 ..\BossKey.ahk；传 .exe 则把 exe 拷进一个空目录再跑全部用例
; （顺带验证"exe 不依赖 icons\ 目录"）。结果写 tests\last-run.txt，退出码 = 失败的检查项数。
; 测试期间不能有别的 BossKey 实例在跑（主脚本是 #SingleInstance Ignore，后起的会被忽略）。
;
; 让路机制：测试必须把窗口切到前台、注入按键，所以只在"物理键鼠空闲 ≥ 12 秒"时才开跑，
; 每个用例前再确认一次——用户一回来操作就自动暂停等待，等不到就中止并如实报告。
; A_TimeIdlePhysical 只统计真人的键鼠输入，本脚本自己注入的按键不算。
; 结束时把焦点还给原来的活动窗口，并把改过的系统状态（静音、开机自启）还原。
; 全程只按 PID 结束自己启动的进程。

; 规范化路径（消掉 ".." 这类相对成分）。主脚本写进快捷方式的是规范化后的绝对路径，比对前要先对齐。
Full(p) {
    buf := Buffer(65536)
    n := DllCall("GetFullPathNameW", "str", p, "uint", 32768, "ptr", buf.Ptr, "ptr", 0, "uint")
    return StrGet(buf.Ptr, n, "UTF-16")
}

gIsExe := A_Args.Length >= 1 && SubStr(A_Args[1], -3) = "exe"
gTarget := Full(A_Args.Length >= 1 ? A_Args[1] : A_ScriptDir "\..\BossKey.ahk")
gTmp := A_ScriptDir "\_tmp"
gExeDir := gTmp "\exe-smoke"      ; 空目录，只放 exe
gLnk := A_Startup "\BossKey.lnk"
gLog := gTmp "\BossKey.log"       ; 主脚本把日志写在配置文件所在目录
gHadLnk := false
gBoss := []               ; 自己启动的所有主脚本实例 {pid, hwnd}，收尾时逐个结束
gMuteBefore := -1         ; 进入会改静音状态的用例时的原始值；-1 = 没改过
gLines := ""
gPass := 0
gFail := 0
gSkip := 0
gWinN := 0
gMyPid := DllCall("GetCurrentProcessId", "uint")
try DirCreate(gTmp)
if gIsExe {
    try DirDelete(gExeDir, 1)
    DirCreate gExeDir
    FileCopy gTarget, gExeDir "\BossKey.exe"
    gTarget := gExeDir "\BossKey.exe"
}
try FileDelete(gLog)
OnError(HarnessError)
InstallKeybdHook     ; 仅为让 A_TimeIdlePhysical 能区分真人与注入输入
InstallMouseHook

; harness 自己出错时不弹框干等：记进结果文件后直接退出
HarnessError(err, type) {
    global gLines, gFail
    gFail += 1
    gLines .= "  [HARNESS] 未捕获异常 " type "：" err.Message "  @ " err.File ":" err.Line "`n"
    Finish()
    ExitApp gFail
}

Finish() {
    global gLines, gPass, gFail, gSkip, gPrev, gBoss, gMuteBefore, gHadLnk, gLnk
    ; 收尾。harness 不管怎么结束（跑完 / 中止 / 自己出错）都不能留下烂摊子：
    ; 没结束的主脚本实例、改过的静音、挪开的用户快捷方式。主脚本实例核对过窗口句柄才结束，防止 PID 被复用。
    DetectHiddenWindows true
    for it in gBoss {
        if it.hwnd && WinExist("ahk_class AutoHotkey ahk_pid " it.pid) = it.hwnd
            try ProcessClose(it.pid)
    }
    DetectHiddenWindows false
    if gMuteBefore >= 0
        try SoundSetMute(gMuteBefore ? true : false)
    if gHadLnk && !FileExist(gLnk) && FileExist(gLnk ".harness-bak")
        FileMove gLnk ".harness-bak", gLnk, 1
    gLines .= "`nSUMMARY: " gPass " passed, " gFail " failed, " gSkip " skipped`n"
    try FileDelete(A_ScriptDir "\last-run.txt")
    FileAppend(gLines, A_ScriptDir "\last-run.txt", "UTF-8")
    if gPrev
        ForceActive(gPrev)
}

; 等用户离开键鼠 idleMs 毫秒（最多 maxWaitMs）。返回是否等到了。
WaitUserIdle(idleMs := 12000, maxWaitMs := 480000) {
    t0 := A_TickCount
    loop {
        if A_TimeIdlePhysical >= idleMs
            return true
        if A_TickCount - t0 >= maxWaitMs
            return false
        Sleep 500
    }
}

; 每个用例前调用：用户正在操作就等；等不到就收尾退出。
Gate(tid, maxWaitMs := 180000) {
    global gLines, gFail
    t0 := A_TickCount
    if !WaitUserIdle(12000, maxWaitMs) {
        gLines .= "`n[ABORT] " tid " 之前用户一直在操作电脑（等了 " Round(maxWaitMs / 60000) " 分钟），剩余用例未跑。`n"
        Finish()
        ExitApp gFail
    }
    waited := A_TickCount - t0
    if waited > 1000
        gLines .= "  (" tid " 开始前等用户空闲 " Round(waited / 1000) " 秒)`n"
}

Say(msg) {
    global gLines
    gLines .= msg "`n"
}

Check(tid, desc, ok, detail := "") {
    global gPass, gFail
    if ok {
        gPass += 1
        Say("  [" tid "] PASS  " desc)
    } else {
        gFail += 1
        Say("  [" tid "] FAIL  " desc (detail = "" ? "" : "  <<< " detail))
    }
    return ok
}

Skip(tid, desc) {
    global gSkip
    gSkip += 1
    Say("  [" tid "] SKIP  " desc)
}

SetupFail(desc) {
    global gFail
    gFail += 1
    Say("  [SETUP] FAIL  " desc)
}

; 多行文本逐行缩进，便于嵌进结果文件
Indent(s) {
    out := ""
    loop Parse, s, "`n", "`r"
        out .= "      " A_LoopField "`n"
    return out
}

IsVis(h) => DllCall("IsWindowVisible", "ptr", h)
IsIco(h) => DllCall("IsIconic", "ptr", h)
IsZoom(h) => DllCall("IsZoomed", "ptr", h)
IsWin(h) => DllCall("IsWindow", "ptr", h)
BootTick() => DllCall("GetTickCount64", "int64")

; 让测试窗口成为前台。普通 WinActivate 受前台锁定限制时成功率不稳，
; 所以先把自己的输入队列挂到前台线程上再 SetForegroundWindow。
ForceActive(h) {
    if !h || WinExist("A") = h
        return !!h
    WinActivate h
    if WinExist("A") = h
        return true
    fg := DllCall("GetForegroundWindow", "ptr")
    fgTid := DllCall("GetWindowThreadProcessId", "ptr", fg, "ptr", 0, "uint")
    myTid := DllCall("GetCurrentThreadId", "uint")
    if fgTid && fgTid != myTid {
        DllCall("AttachThreadInput", "uint", myTid, "uint", fgTid, "int", true)
        DllCall("SetForegroundWindow", "ptr", h)
        DllCall("BringWindowToTop", "ptr", h)
        DllCall("AttachThreadInput", "uint", myTid, "uint", fgTid, "int", false)
    }
    Sleep 120
    return WinExist("A") = h
}

NewWin(title) {
    global gWinN
    gWinN += 1
    pos := Mod(gWinN, 8)
    g := Gui(, title)
    g.Add("Text", "w240 h50 Center", title)
    g.Show("w260 h70 x" (60 + pos * 60) " y" (100 + pos * 70))
    g.BackColor := "F0F0F0"
    return g
}

StatePath(cfg) => cfg ".state"

; 按 ini 语法写一份配置到 tests\_tmp\<name>.ini。
; enc：UTF-16（带 BOM，缺省）/ UTF-8（带 BOM）/ UTF-8-RAW（无 BOM）/ CP0（系统代码页 GBK）
WriteCfg(name, text, enc := "UTF-16") {
    global gTmp
    path := gTmp "\" name ".ini"
    try FileDelete(path)
    f := FileOpen(path, "w", enc)
    f.Write(text)
    f.Close()
    return path
}

; 写成 UTF-16 BE（带 FE FF BOM）。AHK 没有这种编码名，手工交换字节。
WriteCfgBE(name, text) {
    global gTmp
    path := gTmp "\" name ".ini"
    try FileDelete(path)
    n := StrPut(text, "UTF-16")                 ; 含结尾 NUL 的字符数
    buf := Buffer(n * 2 + 2)
    NumPut("ushort", 0xFFFE, buf, 0)            ; BE BOM：内存里是 FE FF 两个字节（小端写入要反过来）
    StrPut(text, buf.Ptr + 2, "UTF-16")
    loop n - 1 {
        off := 2 + (A_Index - 1) * 2
        v := NumGet(buf, off, "ushort")
        NumPut("ushort", (v >> 8) | ((v << 8) & 0xFF00), buf, off)
    }
    f := FileOpen(path, "w")
    f.RawWrite(buf, n * 2)                      ; BOM + 正文（不含 NUL）
    f.Close()
    return path
}

IniText(hk := "^!b", scope := "Active", method := "Hide", mute := 0, notify := 0
    , titles := "", procs := "", decoy := "", decoyRun := "") {
    t := "[General]`n"
    t .= "Hotkey=" hk "`nScope=" scope "`nMethod=" method "`nMuteOnHide=" mute "`nNotify=" notify "`n"
    t .= "[Rules]`nProcesses=" procs "`nTitles=" titles "`n"
    t .= "[Decoy]`nTarget=" decoy "`nRun=" decoyRun "`n"
    return t
}

FileHead(path, n) {
    buf := FileRead(path, "RAW")     ; RAW 选项才返回 Buffer
    if buf.Size < n
        return ""
    s := ""
    loop n
        s .= Format("{:02X} ", NumGet(buf, A_Index - 1, "uchar"))
    return Trim(s)
}

; 整个文件的十六进制，用来断言"主脚本没有改写用户的配置"
FileHex(path) {
    if !FileExist(path)
        return "(missing)"
    buf := FileRead(path, "RAW")
    s := ""
    loop buf.Size
        s .= Format("{:02X}", NumGet(buf, A_Index - 1, "uchar"))
    return s
}

LineCount(path) {
    if !FileExist(path)
        return -1
    t := FileRead(path)
    return t = "" ? 0 : StrSplit(Trim(t, "`r`n"), "`n", "`r").Length
}

; 手写一份状态文件，模拟"主脚本被强杀时留在磁盘上的记录"
; tickDelta：加在头行自开机毫秒数上的偏移；正值 = 看起来像是重启之前写下的
WriteState(cfg, muted, wins, tickDelta := 0) {
    text := "state " (BootTick() + tickDelta) " " (muted ? 1 : 0) "`n"
    for w in wins
        text .= w.Hwnd " " gMyPid " " w.m " " (IsIco(w.Hwnd) ? 1 : 0) "`n"
    try FileDelete(StatePath(cfg))
    FileAppend(text, StatePath(cfg))
}

; 读 UTF-16 BE 文本（交换字节后按 LE 解）
ReadBEText(path) {
    buf := FileRead(path, "RAW")
    n := buf.Size // 2 - 1
    le := Buffer(n * 2)
    loop n {
        v := NumGet(buf, 2 + (A_Index - 1) * 2, "ushort")
        NumPut("ushort", (v >> 8) | ((v << 8) & 0xFF00), le, (A_Index - 1) * 2)
    }
    return StrGet(le.Ptr, n, "UTF-16")
}

BossAlive(b) => ProcessExist(b.pid) != 0

StartBoss(cfg, keepState := false) {
    global gTarget, gTmp, gIsExe
    if !keepState
        try FileDelete(StatePath(cfg))
    ; --startup：省掉每次启动的欢迎气泡（测试期间少打扰）
    if gIsExe
        cmd := '"' gTarget '" --config "' cfg '" --startup'
    else
        cmd := '"' A_AhkPath '" /ErrorStdOut "' gTarget '" --config "' cfg '" --startup'
    Run cmd, gTmp, , &pid
    DetectHiddenWindows true
    h := 0
    loop 100 {
        if h := WinExist("ahk_class AutoHotkey ahk_pid " pid)
            break
        Sleep 50
    }
    DetectHiddenWindows false
    Sleep 700   ; 等自动执行段跑完（注册热键、建托盘）
    b := {pid: pid, hwnd: h}
    gBoss.Push(b)
    if !BossAlive(b)
        SetupFail("主脚本启动后即退出（配置 " cfg "），详见 tests\_tmp\BossKey.log")
    return b
}

StopBoss(b) {
    try ProcessClose(b.pid)
    ProcessWaitClose(b.pid, 4)      ; 已关闭返回 0，超时返回 PID；这里只是确保收尾
}

; 命令行方式启动主脚本做一次 --autostart，等它退出，返回退出码
; 脚本版要带 /force：#SingleInstance 是在自动执行段之前处理的，否则后起的实例直接被忽略
RunAutostart(cfg, mode) {
    global gTarget, gTmp, gIsExe
    if gIsExe
        cmd := '"' gTarget '" --config "' cfg '" --autostart ' mode
    else
        cmd := '"' A_AhkPath '" /ErrorStdOut /force "' gTarget '" --config "' cfg '" --autostart ' mode
    return RunWait(cmd, gTmp)
}

; 主脚本的 OnScriptError 接管了运行期错误：不弹框，只写日志。日志一有内容就是失败。
; 万一还是弹了对话框（说明接管本身失效），也抓出来。
NoError(b, where) {
    global gFail, gLog
    err := FileExist(gLog) ? FileRead(gLog, "UTF-8") : ""
    dlg := ""
    if h := WinExist("ahk_class #32770 ahk_pid " b.pid) {
        for c in WinGetControls(h)
            dlg .= ControlGetText(c, h) " | "
        WinClose h
    }
    if err = "" && dlg = "" && BossAlive(b)
        return true
    gFail += 1
    if err != ""
        Say("  [SETUP] FAIL  主脚本在 " where " 时记了错误日志：`n" Indent(err))
    else if dlg != ""
        Say("  [SETUP] FAIL  主脚本在 " where " 时弹出了对话框: " dlg)
    else
        Say("  [SETUP] FAIL  主脚本在 " where " 时已不在运行")
    try FileDelete(gLog)
    return false
}

; 激活 active（可选）后注入热键，并确认主脚本没有出错、没有退出。
Press(b, keys, active := 0) {
    if !BossAlive(b)
        SetupFail("按热键前主脚本已不在运行")
    if active && !ForceActive(active)
        SetupFail("无法把测试窗口切到前台（hwnd " active "），该项结果不可信")
    SendLevel 1
    SendEvent keys
    Sleep 350
    SendLevel 0
    return NoError(b, "按热键 " keys)
}

; 向主脚本的主窗口发托盘通知消息（AHK_NOTIFYICON = 0x404），返回主脚本回调的结果
TrayMsg(b, msg) => SendMessage(0x404, 0, msg, , b.hwnd)
; 异步版：更接近真实的鼠标点击
PostTray(b, msg) => PostMessage(0x404, 0, msg, , b.hwnd)

;---------- "选择窗口"界面 ----------
; 托盘右键菜单没法用消息去点，主脚本留了一个测试入口：向它的主窗口投递 WM_APP+1（0x8001）就打开界面。
OpenPicker(b) {
    PostMessage 0x8001, 0, 0, , b.hwnd
    h := 0
    loop 100 {
        if h := WinExist("选择窗口 ahk_class AutoHotkeyGUI ahk_pid " b.pid)
            break
        Sleep 50
    }
    Sleep 300
    return h
}

; 把界面切到前台、焦点放到列表上，再发真实按键。
; （ControlSend 走的是 PostMessage，触发不了界面里的快捷键，所以必须用 SendEvent）
PickSend(pick, keys) {
    ForceActive pick
    ControlFocus "SysListView321", pick   ; AHK 自家 GUI 里控件的 ClassNN 是系统类名，不是脚本内部用的 ListView1
    Sleep 60
    SendLevel 1
    SendEvent keys
    Sleep 150
    SendLevel 0
}

; 在关键字框里打字（全选后输入）。焦点没真的落到关键字框就不打，免得把字打进用户正开着的程序里。
PickType(pick, text) {
    if !ForceActive(pick) {
        SetupFail("无法把“选择窗口”界面切到前台，没敢往关键字框里打字")
        return false
    }
    ControlFocus "Edit1", pick
    Sleep 60
    if WinExist("A") != pick || ControlGetFocus(pick) != ControlGetHwnd("Edit1", pick) {
        SetupFail("关键字框没拿到焦点，没敢打字")
        return false
    }
    SendLevel 1
    SendEvent "{Home}+{End}{Delete}"   ; 先清空（有输入法时组字串会盖在选区上，先删掉再打最稳）
    Sleep 50
    SendEvent text
    Sleep 100
    SendLevel 0
    return true
}

; 不动焦点直接按键（模拟在关键字框里打完字直接按 Enter）
PickKeys(pick, keys) {
    if !ForceActive(pick) {
        SetupFail("无法把“选择窗口”界面切到前台，没敢按键")
        return false
    }
    SendLevel 1
    SendEvent keys
    Sleep 150
    SendLevel 0
    return true
}

; 按文字找界面上的控件，返回 ClassNN
PickCtl(pick, needle) {
    for c in WinGetControls(pick) {
        try if InStr(ControlGetText(c, pick), needle) = 1
            return c
    }
    return ""
}

PickChecked(pick, needle) {
    c := PickCtl(pick, needle)
    return c != "" && ControlGetChecked(c, pick)
}

; 界面上"选中：标题（程序）"那一行现在显示的是哪个标题；没有就返回 ""
PickSelectedTitle(pick) {
    c := PickCtl(pick, "选中：")
    if !c
        return ""
    t := ControlGetText(c, pick)
    p := InStr(t, "（")
    return p > 4 ? SubStr(t, 4, p - 4) : ""
}

; 用上下键把选中行移到标题为 title 的窗口上（靠"选中："那一行确认）。到了列表底还找不到就放弃。
PickSelect(pick, title) {
    PickSend pick, "{Home}"
    prev := ""
    loop 400 {
        cur := PickSelectedTitle(pick)
        if cur = title
            return true
        if cur = prev            ; 按了 Down 选中行却没变 = 已经到最后一行
            return false
        prev := cur
        PickSend pick, "{Down}"
    }
    return false
}

; 把界面列表里每一行的标题依次读出来，用 " | " 连接。查"列表里为什么没有某个窗口"用。
PickDump(pick) {
    out := ""
    PickSend pick, "{Home}"
    prev := ""
    loop 400 {
        cur := PickSelectedTitle(pick)
        if cur = prev
            break
        out .= (out = "" ? "" : " | ") cur
        prev := cur
        PickSend pick, "{Down}"
    }
    return out
}

; 等界面关掉
PickGone(pick) {
    loop 40 {
        if !WinExist("ahk_id " pick)
            return true
        Sleep 50
    }
    return false
}

; 界面里所有控件都在客户区之内（布局没有被裁掉）
PickLayoutOk(pick) {
    WinGetClientPos , , &cw, &ch, pick
    x := 0, y := 0, w := 0, h := 0
    for c in WinGetControls(pick) {
        ControlGetPos &x, &y, &w, &h, c, pick
        if x < 0 || y < 0 || x + w > cw + 1 || y + h > ch + 1
            return false
    }
    return true
}

; 配置文件全文。FileRead 的 "UTF-16" 会认 BOM，带 BOM 的 UTF-8 也读得对；
; 无 BOM 的 GBK / UTF-8 和 BE 由 T26d 另行按字节核对。
CfgText(path) => FileRead(path, "UTF-16")

gPrev := WinExist("A")
Say("BossKey TestHarness  " A_YYYY "-" A_MM "-" A_DD " " A_Hour ":" A_Min ":" A_Sec)
Say("target = " gTarget (gIsExe ? "  （已拷进空目录 " gExeDir "）" : ""))
Gate("全部用例", 3300000)   ; 开跑前最多等 55 分钟：用户去吃饭/开会时自动开始

;======================================================================
Say("[T24] 开机自启：命令行 --autostart on|off（在“启动”文件夹里放 / 删快捷方式，内容正确）")
if FileExist(gLnk) {                      ; 这台机器上已经设过：先挪开，测完还原
    gHadLnk := true
    FileMove gLnk, gLnk ".harness-bak", 1
}
cfgT := WriteCfg("t24", IniText("^!b", "Active", "Hide", 0, 0, ""))
code := RunAutostart(cfgT, "on")
Check("T24", "--autostart on：退出码 0", code = 0, "code=" code)
Check("T24", "启动文件夹里出现 BossKey.lnk", FileExist(gLnk) != "", gLnk)
if FileExist(gLnk) {
    FileGetShortcut gLnk, &t, &wd, &args, &desc, &icon
    want := gIsExe ? gTarget : A_AhkPath
    Check("T24", "快捷方式目标是 " (gIsExe ? "exe 本身" : "AutoHotkey64.exe"), t = want, "target=" t)
    Check("T24", "参数带 --startup", InStr(args, "--startup") != 0, "args=" args)
    if !gIsExe
        Check("T24", "参数带主脚本路径", InStr(args, gTarget) != 0, "args=" args)
    Check("T24", "非默认配置路径写进了参数", InStr(args, cfgT) != 0, "args=" args)
    Say("  [T24] INFO  快捷方式：" t " " args)
}
code := RunAutostart(cfgT, "on")
Check("T24", "再次 on（幂等）：退出码 0，快捷方式仍在", code = 0 && FileExist(gLnk) != "", "code=" code)
code := RunAutostart(cfgT, "off")
Check("T24", "--autostart off：退出码 0", code = 0, "code=" code)
Check("T24", "快捷方式已删除", !FileExist(gLnk), gLnk)
code := RunAutostart(cfgT, "off")
Check("T24", "再次 off（幂等）：退出码 0", code = 0, "code=" code)
if gHadLnk
    FileMove gLnk ".harness-bak", gLnk, 1
Check("T24", "这一段没有产生错误日志", !FileExist(gLog), FileExist(gLog) ? FileRead(gLog, "UTF-8") : "")
try FileDelete(gLog)

;======================================================================
Gate("T1")
Say("[T1] Hide + Both：活动窗口与匹配窗口一起藏，再一起回来")
cfg := WriteCfg("t1", IniText("^!b", "Both", "Hide", 0, 0, "BOSSKEY_T1"))
w1 := NewWin("BOSSKEY_T1 alpha")
w2 := NewWin("BOSSKEY_T1 beta")
other := NewWin("BOSSKEY_OTHER t1")
b := StartBoss(cfg)
Press(b, "^!b", w2.Hwnd)
Check("T1", "匹配窗口 alpha 被隐藏", !IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Check("T1", "活动窗口 beta 被隐藏", !IsVis(w2.Hwnd), "vis=" IsVis(w2.Hwnd))
Check("T1", "无关窗口 other 不受影响", IsVis(other.Hwnd), "vis=" IsVis(other.Hwnd))
Check("T1", "状态文件存在且记了 2 个窗口（+1 行头）", LineCount(StatePath(cfg)) = 3, "lines=" LineCount(StatePath(cfg)))
Press(b, "^!b", other.Hwnd)
Check("T1", "alpha 恢复可见", IsVis(w1.Hwnd))
Check("T1", "beta 恢复可见", IsVis(w2.Hwnd))
Check("T1", "beta（触发时的活动窗口）重新成为活动窗口", WinExist("A") = w2.Hwnd, "active=" WinExist("A") " beta=" w2.Hwnd)
Check("T1", "状态文件已删除", !FileExist(StatePath(cfg)))
Press(b, "^!b", w2.Hwnd)   ; 再藏一次，确认循环稳定
Check("T1", "第二次隐藏生效", !IsVis(w2.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T1", "第二次恢复生效", IsVis(w2.Hwnd))
StopBoss(b)
w1.Destroy(), w2.Destroy(), other.Destroy()

;======================================================================
Gate("T2")
Say("[T2] Scope=Rules：活动窗口不匹配规则时自己不被动，恢复时也不抢激活")
cfg := WriteCfg("t2", IniText("^!b", "Rules", "Hide", 0, 0, "BOSSKEY_T2"))
w1 := NewWin("BOSSKEY_T2 matched")
other := NewWin("BOSSKEY_OTHER t2")
b := StartBoss(cfg)
Press(b, "^!b", other.Hwnd)
Check("T2", "匹配窗口被隐藏", !IsVis(w1.Hwnd))
Check("T2", "不匹配的活动窗口仍在", IsVis(other.Hwnd) && WinExist("A") = other.Hwnd)
Press(b, "^!b", other.Hwnd)
Check("T2", "匹配窗口恢复", IsVis(w1.Hwnd))
Check("T2", "恢复出来的窗口没有被激活（SW_SHOWNA 不抢焦点）", WinExist("A") != w1.Hwnd, "active=" WinExist("A") " w1=" w1.Hwnd)
Check("T2", "活动窗口仍是原来的 other", WinExist("A") = other.Hwnd, "active=" WinExist("A") " other=" other.Hwnd)
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T3")
Say("[T3] Scope=Active：只藏活动窗口，匹配规则的其他窗口不动")
cfg := WriteCfg("t3", IniText("^!b", "Active", "Hide", 0, 0, "BOSSKEY_T3"))
w1 := NewWin("BOSSKEY_T3 matched")
other := NewWin("BOSSKEY_OTHER t3")
b := StartBoss(cfg)
Press(b, "^!b", other.Hwnd)
Check("T3", "活动窗口（不匹配规则）被隐藏", !IsVis(other.Hwnd))
Check("T3", "匹配规则的非活动窗口不动", IsVis(w1.Hwnd))
Press(b, "^!b", w1.Hwnd)
Check("T3", "活动窗口恢复", IsVis(other.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T4")
Say("[T4] Method=Minimize：藏 = 最小化，恢复 = 还原")
cfg := WriteCfg("t4", IniText("^!b", "Active", "Minimize", 0, 0, ""))
w1 := NewWin("BOSSKEY_T4")
other := NewWin("BOSSKEY_OTHER t4")
b := StartBoss(cfg)
Press(b, "^!b", w1.Hwnd)
Check("T4", "窗口已最小化且任务栏仍可见", IsIco(w1.Hwnd) && IsVis(w1.Hwnd), "ico=" IsIco(w1.Hwnd) " vis=" IsVis(w1.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T4", "窗口已还原", !IsIco(w1.Hwnd) && IsVis(w1.Hwnd), "ico=" IsIco(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T5")
Say("[T5] 静音：藏时静音 / 恢复时解除 / 藏着时退出也解除 / MuteOnHide=0 不碰静音")
cfg := WriteCfg("t5", IniText("^!b", "Active", "Hide", 1, 0, ""))
muteBefore := SoundGetMute()
gMuteBefore := muteBefore
SoundSetMute(false)                    ; 测试从"未静音"起步；结束时还原成 muteBefore
w1 := NewWin("BOSSKEY_T5")
other := NewWin("BOSSKEY_OTHER t5")
b := StartBoss(cfg)
Press(b, "^!b", w1.Hwnd)
Check("T5", "隐藏后主音量已静音", SoundGetMute() = 1, "mute=" SoundGetMute())
Press(b, "^!b", other.Hwnd)
Check("T5", "恢复后静音解除", SoundGetMute() = 0, "mute=" SoundGetMute())
Press(b, "^!b", w1.Hwnd)
Check("T5", "再次隐藏后处于静音", SoundGetMute() = 1, "mute=" SoundGetMute())
ForceActive other.Hwnd
DetectHiddenWindows true
PostMessage 0x10, 0, 0, , b.hwnd
DetectHiddenWindows false
ProcessWaitClose(b.pid, 4)
Sleep 300
Check("T5", "藏着窗口时正常退出，静音被解除", SoundGetMute() = 0, "mute=" SoundGetMute())
StopBoss(b)
w1.Destroy(), other.Destroy()
cfg := WriteCfg("t5b", IniText("^!b", "Active", "Hide", 0, 0, ""))
w1 := NewWin("BOSSKEY_T5b")
b := StartBoss(cfg)
Press(b, "^!b", w1.Hwnd)
Check("T5", "MuteOnHide=0 时不动静音状态", SoundGetMute() = 0, "mute=" SoundGetMute())
Press(b, "^!b", 0)
StopBoss(b)
w1.Destroy()
SoundSetMute(muteBefore ? true : false)

;======================================================================
Gate("T6")
Say("[T6] Decoy：掩护窗口即使匹配规则也不藏，隐藏后被置前")
cfg := WriteCfg("t6", IniText("^!b", "Both", "Hide", 0, 0, "BOSSKEY", "", "BOSSKEY_DECOY"))
w1 := NewWin("BOSSKEY_T6 secret")
decoy := NewWin("BOSSKEY_DECOY work")
b := StartBoss(cfg)
Press(b, "^!b", w1.Hwnd)
Check("T6", "秘密窗口被隐藏", !IsVis(w1.Hwnd))
Check("T6", "掩护窗口同样匹配规则，但没被藏", IsVis(decoy.Hwnd))
Check("T6", "掩护窗口成为活动窗口", WinExist("A") = decoy.Hwnd, "active=" WinExist("A") " decoy=" decoy.Hwnd)
Press(b, "^!b", decoy.Hwnd)   ; 此时活动窗口是掩护窗口，但仍应执行"恢复"
Check("T6", "再按一次恢复秘密窗口并激活", IsVis(w1.Hwnd) && WinExist("A") = w1.Hwnd, "vis=" IsVis(w1.Hwnd) " active=" WinExist("A"))
StopBoss(b)
w1.Destroy(), decoy.Destroy()

;======================================================================
Gate("T7")
Say("[T7] 热键可配置：Hotkey=^!j")
cfg := WriteCfg("t7", IniText("^!j", "Active", "Hide", 0, 0, ""))
w1 := NewWin("BOSSKEY_T7")
other := NewWin("BOSSKEY_OTHER t7")
b := StartBoss(cfg)
Press(b, "^!b", w1.Hwnd)
Check("T7", "旧热键 ^!b 不再生效", IsVis(w1.Hwnd))
Press(b, "^!j", w1.Hwnd)
Check("T7", "新热键 ^!j 隐藏窗口", !IsVis(w1.Hwnd))
Press(b, "^!j", other.Hwnd)
Check("T7", "新热键 ^!j 恢复窗口", IsVis(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T8")
Say("[T8] 崩溃自愈：主脚本被强杀后，下次启动把窗口找回来")
cfg := WriteCfg("t8", IniText("^!b", "Active", "Hide", 0, 0, ""))
w1 := NewWin("BOSSKEY_T8")
other := NewWin("BOSSKEY_OTHER t8")
b := StartBoss(cfg)
Press(b, "^!b", w1.Hwnd)
Check("T8", "窗口已隐藏", !IsVis(w1.Hwnd))
ProcessClose b.pid   ; 模拟崩溃/被强杀，绕过 OnExit
ProcessWaitClose(b.pid, 4)
Sleep 300
Check("T8", "强杀后窗口仍是隐藏的", !IsVis(w1.Hwnd))
Check("T8", "状态文件留在磁盘上", FileExist(StatePath(cfg)))
b := StartBoss(cfg, true)   ; keepState：这次要让它读到状态文件
Check("T8", "重启后窗口被自动恢复", IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Check("T8", "状态文件已清掉", !FileExist(StatePath(cfg)))
Press(b, "^!b", w1.Hwnd)
Check("T8", "恢复后工具处于空闲态，可再次隐藏", !IsVis(w1.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T8", "恢复后工具仍可正常恢复", IsVis(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T9")
Say("[T9] 退出前恢复：正常关闭脚本时窗口不丢")
cfg := WriteCfg("t9", IniText("^!b", "Active", "Hide", 0, 0, ""))
w1 := NewWin("BOSSKEY_T9")
other := NewWin("BOSSKEY_OTHER t9")
b := StartBoss(cfg)
Press(b, "^!b", w1.Hwnd)
Check("T9", "窗口已隐藏", !IsVis(w1.Hwnd))
DetectHiddenWindows true
PostMessage 0x10, 0, 0, , b.hwnd   ; WM_CLOSE 到主窗口 = 正常退出
DetectHiddenWindows false
closed := ProcessWaitClose(b.pid, 4)   ; 进程已关闭返回 0，超时返回 PID
Check("T9", "脚本已退出", closed = 0, "returned=" closed " pid=" b.pid)
Check("T9", "退出时窗口被恢复", IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Check("T9", "退出时状态文件被清掉", !FileExist(StatePath(cfg)))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T10")
Say("[T10] 托盘：左键单击 = 切换，双击被吞，右键必须弹出菜单")
cfg := WriteCfg("t10", IniText("^!b", "Active", "Hide", 0, 0, ""))
w1 := NewWin("BOSSKEY_T10")
other := NewWin("BOSSKEY_OTHER t10")
b := StartBoss(cfg)
ForceActive w1.Hwnd
PostTray(b, 0x202)   ; 异步投递 WM_LBUTTONUP，更接近真实点击
Sleep 450
Check("T10", "左键单击（异步消息）：窗口被隐藏", !IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Sleep 400
ret := TrayMsg(b, 0x203)   ; 同步发 WM_LBUTTONDBLCLK：要拿到回调的返回值
Sleep 450
; 回调要拦截时返回整数 0（"已答复"）；因此 0 表示被吞掉、切换未发生
Check("T10", "双击消息被吞掉（回调返回整数 0）且不触发切换", ret = 0 && !IsVis(w1.Hwnd), "ret=" ret " vis=" IsVis(w1.Hwnd))
Sleep 400
ForceActive other.Hwnd   ; 先切到别的窗口，才看得出恢复时有没有把原窗口拉回前台
ret := TrayMsg(b, 0x202)   ; 同步发 WM_LBUTTONUP
Sleep 500
Check("T10", "再单击：回调返回整数 0（跳过默认处理），窗口恢复", ret = 0 && IsVis(w1.Hwnd), "ret=" ret " vis=" IsVis(w1.Hwnd))
Check("T10", "从托盘触发时，原活动窗口也被拉回前台", WinExist("A") = w1.Hwnd, "active=" WinExist("A") " w1=" w1.Hwnd)
Check("T10", "结束时状态文件已清掉", !FileExist(StatePath(cfg)))

; 右键：菜单由 AHK 的默认处理弹出。验证"回调没有把它吞掉"最可靠的办法是看菜单窗口真的出现。
; 注意不能同步 SendMessage：菜单是模态循环，会把本线程卡住；用 PostMessage 投递 WM_RBUTTONUP，
; 然后等系统弹出菜单的窗口类 #32768 出现。
PostTray(b, 0x205)                     ; WM_RBUTTONUP 异步投递：AHK 的默认处理会弹菜单
popupHwnd := 0                         ; 不能用 Menu 作变量名：它是内置类
loop 20 {
    Sleep 100
    if popupHwnd := WinExist("ahk_class #32768")
        break
}
Check("T10", "右键：系统菜单真的弹出来了（#32768）", popupHwnd != 0, "menuHwnd=" popupHwnd)
if popupHwnd {
    PostMessage 0x0100, 0x1B, 0, , popupHwnd   ; WM_KEYDOWN VK_ESCAPE：关掉菜单，别挡着后续用例
    Sleep 400
}
NoError(b, "托盘单击 / 右键")
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
; 配置编码：主脚本只在内存里解读，绝不能改写用户的文件
;======================================================================
Gate("T11")
Say("[T11] 配置编码：UTF-8 BOM 的配置含中文关键字（原文件不被改写）")
cfg := WriteCfg("t11", IniText("^!b", "Rules", "Hide", 0, 0, "哔哩哔哩"), "UTF-8")
Check("T11", "测试配置初始是 UTF-8 BOM", FileHead(cfg, 3) = "EF BB BF", FileHead(cfg, 3))
before := FileHex(cfg)
w1 := NewWin("BOSSKEY_T11 哔哩哔哩直播")
other := NewWin("BOSSKEY_OTHER t11")
b := StartBoss(cfg)
Check("T11", "启动后原配置文件一字节未改写", FileHex(cfg) = before)
Press(b, "^!b", other.Hwnd)
Check("T11", "中文关键字匹配成功，目标窗口被隐藏", !IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T11", "恢复", IsVis(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T11b")
Say("[T11b] 配置编码：GBK（无 BOM）的配置含中文关键字")
cfg := WriteCfg("t11b", IniText("^!b", "Rules", "Hide", 0, 0, "哔哩哔哩"), "CP0")
Check("T11b", "测试配置初始无 BOM", !(FileHead(cfg, 3) = "EF BB BF") && !(FileHead(cfg, 2) = "FF FE"), FileHead(cfg, 3))
before := FileHex(cfg)
w1 := NewWin("BOSSKEY_T11b 哔哩哔哩直播")
other := NewWin("BOSSKEY_OTHER t11b")
b := StartBoss(cfg)
Check("T11b", "启动后原配置文件一字节未改写", FileHex(cfg) = before)
Press(b, "^!b", other.Hwnd)
Check("T11b", "GBK 中文被正确解读，目标窗口被隐藏", !IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T11b", "恢复", IsVis(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T11c")
Say("[T11c] 配置编码：UTF-8 无 BOM 的配置含中文关键字")
cfg := WriteCfg("t11c", IniText("^!b", "Rules", "Hide", 0, 0, "哔哩哔哩"), "UTF-8-RAW")
Check("T11c", "测试配置初始无 BOM", !(FileHead(cfg, 3) = "EF BB BF"), FileHead(cfg, 3))
before := FileHex(cfg)
w1 := NewWin("BOSSKEY_T11c 哔哩哔哩直播")
other := NewWin("BOSSKEY_OTHER t11c")
b := StartBoss(cfg)
Check("T11c", "启动后原配置文件一字节未改写", FileHex(cfg) = before)
Press(b, "^!b", other.Hwnd)
Check("T11c", "无 BOM 的 UTF-8 中文被正确解读，目标窗口被隐藏", !IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T11c", "恢复", IsVis(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T11d")
Say("[T11d] 纯 ASCII 配置：功能正常，保持原样")
cfg := WriteCfg("t11d", IniText("^!b", "Active", "Hide", 0, 0, ""), "CP0")
before := FileHex(cfg)
w1 := NewWin("BOSSKEY_T11d")
other := NewWin("BOSSKEY_OTHER t11d")
b := StartBoss(cfg)
Check("T11d", "纯 ASCII 文件未被改写", FileHex(cfg) = before)
Press(b, "^!b", w1.Hwnd)
Check("T11d", "功能正常", !IsVis(w1.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T11d", "恢复", IsVis(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T11e")
Say("[T11e] GBK 无 BOM，关键字全是“碰巧也是合法 UTF-8”的汉字（隆 / 楼 / 忙）：不能被误判成 UTF-8")
; 这三个字的 GBK 编码 C2 A1 / C2 A5 / C3 A6 恰好是合法的 UTF-8 两字节序列。
; 若判定逻辑写成"能按 UTF-8 解码就是 UTF-8"，关键字会变成 ¡ ¥ æ，永远匹配不上。
cfg := WriteCfg("t11e", IniText("^!b", "Rules", "Hide", 0, 0, "隆楼忙"), "CP0")
Check("T11e", "测试配置初始无 BOM", !(FileHead(cfg, 3) = "EF BB BF") && !(FileHead(cfg, 2) = "FF FE"), FileHead(cfg, 3))
before := FileHex(cfg)
w1 := NewWin("BOSSKEY_T11e 隆楼忙直播")
other := NewWin("BOSSKEY_OTHER t11e")
b := StartBoss(cfg)
Check("T11e", "启动后原配置文件一字节未改写", FileHex(cfg) = before)
Press(b, "^!b", other.Hwnd)
Check("T11e", "按 GBK 解读，歧义汉字关键字匹配成功", !IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T11e", "恢复", IsVis(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T11f")
Say("[T11f] 配置编码：UTF-16 BE（FE FF）的配置含中文关键字")
cfg := WriteCfgBE("t11f", IniText("^!b", "Rules", "Hide", 0, 0, "哔哩哔哩"))
Check("T11f", "测试配置初始是 UTF-16 BE BOM", FileHead(cfg, 2) = "FE FF", FileHead(cfg, 2))
before := FileHex(cfg)
w1 := NewWin("BOSSKEY_T11f 哔哩哔哩直播")
other := NewWin("BOSSKEY_OTHER t11f")
b := StartBoss(cfg)
Check("T11f", "启动后原配置文件一字节未改写", FileHex(cfg) = before)
Press(b, "^!b", other.Hwnd)
Check("T11f", "BE 中文被正确解读，目标窗口被隐藏", !IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T11f", "恢复", IsVis(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T12")
Say("[T12] 非法热键回退到 ^!b")
cfg := WriteCfg("t12", IniText("^!xyz", "Active", "Hide", 0, 0, ""))
w1 := NewWin("BOSSKEY_T12")
other := NewWin("BOSSKEY_OTHER t12")
b := StartBoss(cfg)
Press(b, "^!b", w1.Hwnd)
Check("T12", "非法热键不会让脚本崩溃，回退到 ^!b 并生效", !IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T12", "恢复", IsVis(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T16")
Say("[T16] Hide + Rules：原本最小化的匹配窗口藏后恢复，仍保持最小化")
cfg := WriteCfg("t16", IniText("^!b", "Rules", "Hide", 0, 0, "BOSSKEY_T16"))
w1 := NewWin("BOSSKEY_T16 minimized")
other := NewWin("BOSSKEY_OTHER t16")
WinMinimize w1.Hwnd
Sleep 200
b := StartBoss(cfg)
Press(b, "^!b", other.Hwnd)
Check("T16", "最小化的匹配窗口也被隐藏", !IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T16", "恢复后可见且仍是最小化状态", IsVis(w1.Hwnd) && IsIco(w1.Hwnd), "vis=" IsVis(w1.Hwnd) " ico=" IsIco(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T16b")
Say("[T16b] Hide：最大化的窗口藏后恢复，仍是最大化")
cfg := WriteCfg("t16b", IniText("^!b", "Active", "Hide", 0, 0, ""))
w1 := NewWin("BOSSKEY_T16b")
other := NewWin("BOSSKEY_OTHER t16b")
ForceActive w1.Hwnd
WinMaximize w1.Hwnd
Sleep 200
b := StartBoss(cfg)
Press(b, "^!b", w1.Hwnd)
Check("T16b", "已隐藏", !IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T16b", "恢复后可见、仍是最大化、没有变成最小化", IsVis(w1.Hwnd) && IsZoom(w1.Hwnd) && !IsIco(w1.Hwnd)
    , "vis=" IsVis(w1.Hwnd) " zoom=" IsZoom(w1.Hwnd) " ico=" IsIco(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T17")
Say("[T17] Method=Minimize：最大化的窗口最小化后恢复，仍保持最大化")
cfg := WriteCfg("t17", IniText("^!b", "Active", "Minimize", 0, 0, ""))
w1 := NewWin("BOSSKEY_T17")
other := NewWin("BOSSKEY_OTHER t17")
ForceActive w1.Hwnd
WinMaximize w1.Hwnd
Sleep 200
b := StartBoss(cfg)
Press(b, "^!b", w1.Hwnd)
Check("T17", "已最小化", IsIco(w1.Hwnd), "ico=" IsIco(w1.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T17", "恢复后仍是最大化", !IsIco(w1.Hwnd) && IsZoom(w1.Hwnd), "ico=" IsIco(w1.Hwnd) " zoom=" IsZoom(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T18")
Say("[T18] 陈旧状态文件：记录时间晚于当前开机时间（= 中间重启过）就不去动窗口")
cfg := WriteCfg("t18", IniText("^!b", "Active", "Hide", 0, 0, ""))
w1 := NewWin("BOSSKEY_T18 visible")
other := NewWin("BOSSKEY_OTHER t18")
WriteState(cfg, false, [{Hwnd: w1.Hwnd, m: "Hide"}], 86400000)   ; 头里的时间在"未来"
b := StartBoss(cfg, true)
Check("T18", "启动后状态文件被清掉", !FileExist(StatePath(cfg)))
Check("T18", '当前可见的窗口没有被当成"上次藏的"动过', IsVis(w1.Hwnd) && !IsIco(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Press(b, "^!b", w1.Hwnd)
Check("T18", "工具处于空闲态，可以正常隐藏", !IsVis(w1.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T18", "恢复", IsVis(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T19")
Say("[T19] 崩溃时留下的静音：按状态文件的记录解除")
cfg := WriteCfg("t19", IniText("^!b", "Active", "Hide", 0, 0, ""))
w1 := NewWin("BOSSKEY_T19")
other := NewWin("BOSSKEY_OTHER t19")
muteBefore := SoundGetMute()
gMuteBefore := muteBefore
SoundSetMute(true)
WriteState(cfg, true, [{Hwnd: w1.Hwnd, m: "Hide"}])
b := StartBoss(cfg, true)
Check("T19", "状态里的窗口被恢复", IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Check("T19", "残留的静音被解除", SoundGetMute() = 0, "mute=" SoundGetMute())
Check("T19", "状态文件已清掉", !FileExist(StatePath(cfg)))
StopBoss(b)
SoundSetMute(muteBefore ? true : false)   ; 无论断言结果如何都还原成测试前的状态
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T20")
Say("[T20] Method=Minimize + Rules：本来就最小化的窗口不该在恢复时被弹出来")
cfg := WriteCfg("t20", IniText("^!b", "Rules", "Minimize", 0, 0, "BOSSKEY_T20"))
w1 := NewWin("BOSSKEY_T20 pre-minimized")
w2 := NewWin("BOSSKEY_T20 normal")
other := NewWin("BOSSKEY_OTHER t20")
WinMinimize w1.Hwnd
Sleep 200
b := StartBoss(cfg)
Press(b, "^!b", other.Hwnd)
Check("T20", "正常的匹配窗口被最小化", IsIco(w2.Hwnd), "ico=" IsIco(w2.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T20", "恢复后：正常窗口还原", !IsIco(w2.Hwnd), "ico=" IsIco(w2.Hwnd))
Check("T20", "恢复后：原本最小化的窗口仍是最小化", IsIco(w1.Hwnd), "ico=" IsIco(w1.Hwnd))
StopBoss(b)
w1.Destroy(), w2.Destroy(), other.Destroy()

;======================================================================
Gate("T21")
Say("[T21] 活动窗口是桌面时按热键：什么也不发生")
cfg := WriteCfg("t21", IniText("^!b", "Active", "Hide", 0, 0, ""))
other := NewWin("BOSSKEY_OTHER t21")
desk := WinExist("ahk_class Progman")
if !desk
    desk := WinExist("ahk_class WorkerW")
b := StartBoss(cfg)
if desk && ForceActive(desk) {
    Press(b, "^!b")
    Check("T21", "桌面仍然可见", IsVis(desk))
    Check("T21", "没有产生状态文件（工具仍空闲）", !FileExist(StatePath(cfg)))
    ForceActive other.Hwnd
    Press(b, "^!b", other.Hwnd)
    Check("T21", "紧接着对普通窗口隐藏仍然正常", !IsVis(other.Hwnd))
    Press(b, "^!b", desk)
    Check("T21", "恢复", IsVis(other.Hwnd))
} else {
    Skip("T21", "无法把桌面切到前台")
}
StopBoss(b)
other.Destroy()

;======================================================================
Gate("T22")
Say("[T22] 活动窗口就是掩护窗口时按热键：不藏它")
cfg := WriteCfg("t22", IniText("^!b", "Active", "Hide", 0, 0, "", "", "BOSSKEY_DECOY"))
decoy := NewWin("BOSSKEY_DECOY t22")
b := StartBoss(cfg)
Press(b, "^!b", decoy.Hwnd)
Check("T22", "掩护窗口没有被藏", IsVis(decoy.Hwnd))
Check("T22", "没有产生状态文件", !FileExist(StatePath(cfg)))
StopBoss(b)
decoy.Destroy()

;======================================================================
Gate("T23")
Say("[T23] 藏着的窗口中有一个自己关掉了：其余的照常恢复，工具回到空闲态")
cfg := WriteCfg("t23", IniText("^!b", "Rules", "Hide", 0, 0, "BOSSKEY_T23"))
w1 := NewWin("BOSSKEY_T23 gone")
w2 := NewWin("BOSSKEY_T23 stays")
other := NewWin("BOSSKEY_OTHER t23")
b := StartBoss(cfg)
Press(b, "^!b", other.Hwnd)
Check("T23", "两个匹配窗口都被隐藏", !IsVis(w1.Hwnd) && !IsVis(w2.Hwnd), "w1=" IsVis(w1.Hwnd) " w2=" IsVis(w2.Hwnd))
h1 := w1.Hwnd                         ; 先存句柄：Destroy 之后再读 Gui.Hwnd 会抛 "Gui has no window"
w1.Destroy()                          ; 隐藏期间窗口自己关了。（AHK v2 的 Gui 收到 WM_CLOSE 只会隐藏、不会销毁，
Sleep 200                             ; WinClose 同理——实测；所以这里直接销毁，模拟"句柄已失效"）
Check("T23", "（前置）其中一个窗口已不存在", !IsWin(h1))
Press(b, "^!b", other.Hwnd)
Check("T23", "还在的那个被恢复", IsVis(w2.Hwnd), "vis=" IsVis(w2.Hwnd))
Check("T23", "状态文件已清掉（失效的记录没有残留）", !FileExist(StatePath(cfg)))
Press(b, "^!b", w2.Hwnd)
Check("T23", "工具已回到空闲态：可以再次隐藏", !IsVis(w2.Hwnd), "vis=" IsVis(w2.Hwnd))
Press(b, "^!b", other.Hwnd)
Check("T23", "再次恢复正常", IsVis(w2.Hwnd))
StopBoss(b)
w2.Destroy(), other.Destroy()

;======================================================================
Gate("T25")
Say("[T25] 关机 / 注销查询（WM_QUERYENDSESSION）：先把窗口还回去")
cfg := WriteCfg("t25", IniText("^!b", "Active", "Hide", 0, 0, ""))
w1 := NewWin("BOSSKEY_T25")
other := NewWin("BOSSKEY_OTHER t25")
b := StartBoss(cfg)
Press(b, "^!b", w1.Hwnd)
Check("T25", "窗口已隐藏", !IsVis(w1.Hwnd))
Sleep 600   ; 等热键线程里的 KeyWait 结束，主脚本回到空闲
DetectHiddenWindows true
SendMessage 0x0011, 0, 0, , b.hwnd   ; 只发给主脚本自己的窗口，不影响系统
DetectHiddenWindows false
Sleep 300
Check("T25", "收到查询后窗口被恢复", IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Check("T25", "状态文件已清掉", !FileExist(StatePath(cfg)))
alive := BossAlive(b)
Say("  [T25] INFO  发送查询后主脚本" (alive ? "仍在运行" : "已按正常关机流程自行退出") "（两种都符合预期）")
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
;======================================================================
; "选择窗口"界面
;======================================================================
PickCfgText := "; 测试注释：这一行要保留`n[General]`nHotkey=^!b`nScope=Both`n`n[Rules]`n; 规则注释`nProcesses=`nTitles=`n`n[Decoy]`nTarget=`nRun=`n"

Gate("T26")
Say("[T26] 选择窗口：按标题隐藏 / 显示它 / 现状回显 / 取消不改文件 / 改回不管")
cfg := WriteCfg("t26", PickCfgText)
w1 := NewWin("BOSSKEY_PICK_A")
w2 := NewWin("BOSSKEY_PICK_B")
other := NewWin("BOSSKEY_OTHER pick")
b := StartBoss(cfg)
pick := OpenPicker(b)
Check("T26", "投递 0x8001 后“选择窗口”界面打开", pick != 0, "hwnd=" pick)
if pick {
    Check("T26", "界面上的控件都在客户区内（布局没被裁掉）", PickLayoutOk(pick))
    Check("T26", "列表里能找到测试窗口 A", PickSelect(pick, "BOSSKEY_PICK_A"))
    Check("T26", "A 初始是“不管”", PickChecked(pick, "不管"))
    PickSend pick, "h"
    Check("T26", "按 H：A 变为“隐藏”，默认按“标题包含”", PickChecked(pick, "隐藏") && PickChecked(pick, "标题包含："))
    Check("T26", "关键字框里是这个窗口的标题", ControlGetText("Edit1", pick) = "BOSSKEY_PICK_A", ControlGetText("Edit1", pick))
    PickSend pick, "p"
    Check("T26", "按 P：切换成“整个程序”", PickChecked(pick, "整个程序"))
    PickSend pick, "p"
    Check("T26", "再按 P：切回“标题包含”", PickChecked(pick, "标题包含："))
    Check("T26", "列表里能找到测试窗口 B", PickSelect(pick, "BOSSKEY_PICK_B"))
    PickSend pick, "s"
    Check("T26", "按 S：B 变为“显示它”", PickChecked(pick, "显示它"))
    PickSend pick, "{Enter}"
    Check("T26", "按 Enter 保存后界面关闭", PickGone(pick))
}
t := CfgText(cfg)
Check("T26", "配置里写入了标题规则和显示窗口", InStr(t, "Titles=BOSSKEY_PICK_A") && InStr(t, "Target=BOSSKEY_PICK_B"), t)
Check("T26", "配置里的注释行都还在", InStr(t, "; 测试注释：这一行要保留") && InStr(t, "; 规则注释"))
Check("T26", "配置的其它键没被动", InStr(t, "Hotkey=^!b") && InStr(t, "Scope=Both") && InStr(t, "Processes="))
Press(b, "^!b", other.Hwnd)
Check("T26", "按热键：A（隐藏）不见了", !IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Check("T26", "按热键：B（显示它）还在，并且被切到了前面", IsVis(w2.Hwnd) && WinExist("A") = w2.Hwnd
    , "vis=" IsVis(w2.Hwnd) " active=" WinExist("A"))
Press(b, "^!b", w2.Hwnd)
Check("T26", "恢复后 A 回来", IsVis(w1.Hwnd))
pick := OpenPicker(b)          ; 再打开：现状应该如实回显
if pick {
    Check("T26", "重新打开：A 回显为“隐藏”", PickSelect(pick, "BOSSKEY_PICK_A") && PickChecked(pick, "隐藏"))
    Check("T26", "重新打开：B 回显为“显示它”", PickSelect(pick, "BOSSKEY_PICK_B") && PickChecked(pick, "显示它"))
    PickSend pick, "h"         ; 改了但不保存
    PickSend pick, "{Esc}"
    Check("T26", "按 Esc 取消，界面关闭", PickGone(pick))
}
Check("T26", "取消不改配置", CfgText(cfg) = t)
pick := OpenPicker(b)
if pick {
    Check("T26", "选中 A 准备改回不管", PickSelect(pick, "BOSSKEY_PICK_A"))
    PickSend pick, "n"
    Check("T26", "按 N：A 变为“不管”", PickChecked(pick, "不管"))
    PickSend pick, "{Enter}"
    Check("T26", "保存后界面关闭", PickGone(pick))
}
t2 := CfgText(cfg)
Check("T26", "配置里 A 的规则被删掉，B 的显示规则保留", !InStr(t2, "Titles=BOSSKEY_PICK_A") && InStr(t2, "Target=BOSSKEY_PICK_B"), t2)
Press(b, "^!b", other.Hwnd)
Check("T26", "按热键：A 不再被藏", IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Check("T26", "按热键：B 仍是显示窗口并切到前面", WinExist("A") = w2.Hwnd, "active=" WinExist("A"))
Press(b, "^!b", w2.Hwnd)
StopBoss(b)
w1.Destroy(), w2.Destroy(), other.Destroy()

;======================================================================
Gate("T26b")
Say("[T26b] 选择窗口：“整个程序”写进 Processes（只核对配置——本机其它 AHK 脚本也是同一个进程名，不按热键）")
cfg := WriteCfg("t26b", PickCfgText)
w1 := NewWin("BOSSKEY_PICK_C")
other := NewWin("BOSSKEY_OTHER pick2")
b := StartBoss(cfg)
pick := OpenPicker(b)
if pick && Check("T26b", "选中测试窗口 C", PickSelect(pick, "BOSSKEY_PICK_C")) {
    PickSend pick, "h"
    PickSend pick, "p"
    Check("T26b", "按 H、P：变成“隐藏（整个程序）”", PickChecked(pick, "隐藏") && PickChecked(pick, "整个程序"))
    PickSend pick, "{Enter}"
    Check("T26b", "保存后界面关闭", PickGone(pick))
}
t := CfgText(cfg)
Check("T26b", "配置里写入的是进程名，没有写标题规则", InStr(t, "Processes=AutoHotkey64.exe") && !InStr(t, "Titles=BOSSKEY_PICK_C"), t)
pick := OpenPicker(b)
if pick && Check("T26b", "重新打开：C 回显为“隐藏（整个程序）”", PickSelect(pick, "BOSSKEY_PICK_C") && PickChecked(pick, "整个程序")) {
    PickSend pick, "n"
    PickSend pick, "{Enter}"
    Check("T26b", "改回不管并保存，界面关闭", PickGone(pick))
}
t2 := CfgText(cfg)
Check("T26b", "配置里的进程规则被删掉", InStr(t2, "Processes=`r`n") || InStr(t2, "Processes=`n"), t2)
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T26c")
Say("[T26c] 选择窗口：隐藏范围是 Active 时保存隐藏规则，自动改成 Both")
cfg := WriteCfg("t26c", StrReplace(PickCfgText, "Scope=Both", "Scope=Active"))
w1 := NewWin("BOSSKEY_PICK_D")
other := NewWin("BOSSKEY_OTHER pick3")
b := StartBoss(cfg)
pick := OpenPicker(b)
if pick && Check("T26c", "选中测试窗口 D", PickSelect(pick, "BOSSKEY_PICK_D")) {
    PickSend pick, "h"
    PickSend pick, "{Enter}"
    Check("T26c", "保存后界面关闭", PickGone(pick))
}
t := CfgText(cfg)
Check("T26c", "配置里 Scope 变成了 Both，规则也写入", InStr(t, "Scope=Both") && InStr(t, "Titles=BOSSKEY_PICK_D"), t)
Press(b, "^!b", other.Hwnd)
Check("T26c", "按热键：不在前台的 D 也被藏（规则生效）", !IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Press(b, "^!b")                  ; D 正藏着（切不到前台），不指定窗口直接按热键恢复
Check("T26c", "恢复", IsVis(w1.Hwnd))
StopBoss(b)
w1.Destroy(), other.Destroy()

;======================================================================
Gate("T26d")
Say("[T26d] 选择窗口：五种编码的配置，保存后编码、注释、换行都不变")
w1 := NewWin("BOSSKEY_PICK_E")
other := NewWin("BOSSKEY_OTHER pick4")
for enc in ["UTF-16", "UTF-8", "UTF-8-RAW", "CP0", "BE"] {
    cfg := enc = "BE" ? WriteCfgBE("t26d", PickCfgText) : WriteCfg("t26d", PickCfgText, enc)
    headBytes := enc = "UTF-8" ? 3 : 2                      ; 带 BOM 的 UTF-8 要看前三字节
    bomBefore := FileHead(cfg, headBytes)
    b := StartBoss(cfg)
    pick := OpenPicker(b)
    ok := pick && PickSelect(pick, "BOSSKEY_PICK_E")
    if ok {
        PickSend pick, "h"
        PickSend pick, "{Enter}"
    }
    gone := pick && PickGone(pick)
    StopBoss(b)
    t := enc = "BE" ? ReadBEText(cfg) : FileRead(cfg, enc)   ; FileRead 的 "UTF-16" 不认 BE 的 BOM
    Check("T26d", enc "：保存成功、界面关闭", ok && gone)
    Check("T26d", enc "：文件开头的字节（BOM）没变", FileHead(cfg, headBytes) = bomBefore, FileHead(cfg, 4))
    Check("T26d", enc "：规则写入、注释保留、其它键不动", InStr(t, "Titles=BOSSKEY_PICK_E") && InStr(t, "; 测试注释：这一行要保留")
        && InStr(t, "Hotkey=^!b") && InStr(t, "Run="), t)
    Check("T26d", enc "：没留下临时文件", !FileExist(cfg ".tmp"))
    try FileDelete(StatePath(cfg))
}
w1.Destroy(), other.Destroy()

;================================================================------
; 改成"别的规则"的方向：旧规则要真的被换掉。配置里预先放一条管着两个窗口的规则，
; 只改其中一个窗口，另一个（没动过）不许把旧规则补回去（只核对配置）。
;======================================================================
Gate("T26e")
Say("[T26e] 选择窗口：“显示它”改成“隐藏”——同规则的另一个窗口不许把显示规则补回去")
cfg := WriteCfg("t26e", StrReplace(PickCfgText, "Target=", "Target=BOSSKEY_T26E"))
w1 := NewWin("BOSSKEY_T26E_ONE")
w2 := NewWin("BOSSKEY_T26E_TWO")
b := StartBoss(cfg)
pick := OpenPicker(b)
if pick && Check("T26e", "两个窗口都回显为“显示它（标题包含）”", PickSelect(pick, "BOSSKEY_T26E_ONE") && PickChecked(pick, "显示它")
    && PickChecked(pick, "标题包含：") && PickSelect(pick, "BOSSKEY_T26E_TWO") && PickChecked(pick, "显示它")) {
    PickSelect(pick, "BOSSKEY_T26E_ONE")
    PickSend pick, "h"
    Check("T26e", "选中 ONE 按 H：变成“隐藏（标题包含）”", PickChecked(pick, "隐藏") && PickChecked(pick, "标题包含："))
    PickSend pick, "{Enter}"
    Check("T26e", "保存后界面关闭", PickGone(pick))
}
t := CfgText(cfg)
Check("T26e", "配置：显示规则被删掉、隐藏规则写入", InStr(t, "Titles=BOSSKEY_T26E") && !InStr(t, "Target=BOSSKEY_T26E"), t)
pick := OpenPicker(b)
if pick {
    Check("T26e", "重新打开：ONE 是“隐藏”，不再是“显示它”", PickSelect(pick, "BOSSKEY_T26E_ONE") && PickChecked(pick, "隐藏"))
    PickSend pick, "{Esc}"
}
StopBoss(b)
w1.Destroy(), w2.Destroy()

;======================================================================
Gate("T26f")
Say("[T26f] 选择窗口：“标题包含”改成“整个程序”——旧的关键字规则要删掉，同关键字的另一个窗口不许把它补回去")
cfg := WriteCfg("t26f", StrReplace(PickCfgText, "Titles=", "Titles=BOSSKEY_T26F"))
w1 := NewWin("BOSSKEY_T26F_ONE")
w2 := NewWin("BOSSKEY_T26F_TWO")
b := StartBoss(cfg)
pick := OpenPicker(b)
if pick && Check("T26f", "两个窗口都回显为“隐藏（标题包含）”", PickSelect(pick, "BOSSKEY_T26F_ONE") && PickChecked(pick, "隐藏")
    && PickChecked(pick, "标题包含：") && PickSelect(pick, "BOSSKEY_T26F_TWO") && PickChecked(pick, "隐藏")) {
    PickSelect(pick, "BOSSKEY_T26F_ONE")
    PickSend pick, "p"
    Check("T26f", "选中 ONE 按 P：变成“隐藏（整个程序）”", PickChecked(pick, "隐藏") && PickChecked(pick, "整个程序"))
    PickSend pick, "{Enter}"
    Check("T26f", "保存后界面关闭", PickGone(pick))
}
t := CfgText(cfg)
Check("T26f", "配置：进程规则写入、关键字规则被删掉", InStr(t, "Processes=AutoHotkey64.exe") && !InStr(t, "Titles=BOSSKEY_T26F"), t)
pick := OpenPicker(b)
if pick {
    Check("T26f", "重新打开：ONE 回显为“隐藏（整个程序）”，不再是标题规则", PickSelect(pick, "BOSSKEY_T26F_ONE")
        && PickChecked(pick, "隐藏") && PickChecked(pick, "整个程序"))
    PickSend pick, "{Esc}"
}
StopBoss(b)
w1.Destroy(), w2.Destroy()

;======================================================================
Gate("T26g")
Say("[T26g] 选择窗口：关键字框里把关键字改短，保存的是改短后的；在框里打完字按 Enter 保存（输入法组字时第一个 Enter 先上屏）")
cfg := WriteCfg("t26g", PickCfgText)
w1 := NewWin("BOSSKEY_T26G_KWDEMO - player")
other := NewWin("BOSSKEY_OTHER pick5")
b := StartBoss(cfg)
pick := OpenPicker(b)
found := pick && PickSelect(pick, "BOSSKEY_T26G_KWDEMO - player")
if pick && Check("T26g", "选中测试窗口", found, found ? "" : "vis=" IsVis(w1.Hwnd) " list=" PickDump(pick)) {
    PickSend pick, "h"
    Check("T26g", "按 H 后关键字框里是完整标题", ControlGetText("Edit1", pick) = "BOSSKEY_T26G_KWDEMO - player", ControlGetText("Edit1", pick))
    if PickType(pick, "KWDEMO") {
        ; 本机中文输入法开着：键入的字母先进输入法的组字串，关键字框里要等上屏才看得到。
        ; 第一个 Enter 若被输入法拿去上屏，界面不会关，再按一次才是保存；输入法没在组字则直接保存。
        if PickKeys(pick, "{Enter}") {
            if PickGone(pick) {
                Say("  (T26g) 输入法没在组字：第一个 Enter 直接保存了")
            } else {
                Check("T26g", "输入法组字中：第一个 Enter 把字母上屏，界面不关", ControlGetText("Edit1", pick) = "KWDEMO", ControlGetText("Edit1", pick))
                if PickKeys(pick, "{Enter}")
                    Check("T26g", "再按 Enter 才保存，界面关闭", PickGone(pick))
            }
        }
    }
}
t := CfgText(cfg)
Check("T26g", "配置里写入的是改短后的关键字", InStr(t, "Titles=KWDEMO") && !InStr(t, "Titles=BOSSKEY_T26G"), t)
Press(b, "^!b", other.Hwnd)
Check("T26g", "按热键：不在前台的窗口因标题含改短的关键字被藏（规则生效）", !IsVis(w1.Hwnd), "vis=" IsVis(w1.Hwnd))
Press(b, "^!b")                  ; 测试窗口都藏着，不指定窗口直接按热键恢复
Check("T26g", "恢复", IsVis(w1.Hwnd))
pick := OpenPicker(b)
if pick {
    Check("T26g", "重新打开：回显“隐藏（标题包含）”，关键字框里是改短后的关键字", PickSelect(pick, "BOSSKEY_T26G_KWDEMO - player")
        && PickChecked(pick, "隐藏") && PickChecked(pick, "标题包含：") && ControlGetText("Edit1", pick) = "KWDEMO", ControlGetText("Edit1", pick))
    PickSend pick, "{Esc}"
}
StopBoss(b)
w1.Destroy(), other.Destroy()

Say("")
Check("END", "全程没有留下错误日志", !FileExist(gLog), FileExist(gLog) ? FileRead(gLog, "UTF-8") : "")
Finish()
ExitApp gFail
