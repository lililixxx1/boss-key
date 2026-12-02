#Requires AutoHotkey v2.0
#SingleInstance Ignore
#WinActivateForce
; 版本信息用 -SetName / -SetDescription / -SetVersion：本机 Ahk2Exe 1.1.37.02a2 不认较新的 -SetProp（报 D2 Invalid directive）
;@Ahk2Exe-SetName BossKey
;@Ahk2Exe-SetDescription 老板键 - 一键隐藏/恢复窗口
;@Ahk2Exe-SetVersion 1.0.0.0
;@Ahk2Exe-SetMainIcon icons\boss-key.ico
; 两枚托盘图标嵌进 exe（资源 101 = 空闲，102 = 隐藏中），exe 拷到别的目录也能用
;@Ahk2Exe-AddResource icons\boss-key.ico, 101
;@Ahk2Exe-AddResource icons\boss-key-hidden.ico, 102
; BossKey —— 老板键。按一个全局热键把窗口藏起来，再按一次全部恢复。
; 行为规格与设计依据见同目录 PLAN.md。

Persistent
AppTitle := "BossKey"
DefHotkey := "^!b"

gCfgPath := ""
gStatePath := ""
gLogPath := ""
gCfg := {}
gHidden := Map()        ; hwnd -> {pid, method, iconic}
gLastActive := 0        ; 触发隐藏时的活动窗口，恢复时重新激活
gMutedByUs := false
gCurHotkey := ""
gHotkeyOn := true
gCurIcon := ""
gLastToggle := 0
gStartup := false
gAutostart := ""         ; 命令行 --autostart on|off：设置开机自启后退出
gMyPid := DllCall("GetCurrentProcessId", "uint")
gPick := ""              ; "选择窗口"界面开着时的状态；没开 = ""

DefaultIni := "
( Join`r`n
[General]
; 热键，AutoHotkey v2 写法：^=Ctrl  !=Alt  +=Shift  #=Win
Hotkey=^!b
; 隐藏范围：Active=仅当前窗口  Rules=仅匹配下方规则的窗口  Both=两者
Scope=Both
; 隐藏方式：Hide=彻底隐藏（任务栏和 Alt+Tab 都看不到）  Minimize=仅最小化
Method=Hide
; 隐藏时顺带静音系统主音量，恢复时自动解除
MuteOnHide=1
; 隐藏/恢复时弹气泡提示（老板键建议关掉）
Notify=0

[Rules]
; 进程名，多个用 | 分隔，例如 mpv.exe|vlc.exe
Processes=
; 窗口标题关键字（包含即匹配），多个用 | 分隔
Titles=

[Decoy]
; 掩护窗口：隐藏后切到它。填进程名（excel.exe）或标题关键字；留空不切换
Target=
; 找不到掩护窗口时要启动的程序；留空不启动
Run=
)"

;---------------------------------------------------------------------------
; 启动
;---------------------------------------------------------------------------
Main() {
    global
    ParseArgs()
    gStatePath := gCfgPath ".state"
    cfgDir := ""
    SplitPath gCfgPath, , &cfgDir
    gLogPath := (cfgDir = "" ? A_ScriptDir : cfgDir) "\BossKey.log"
    OnError(OnScriptError)
    LoadConfig()
    if gAutostart != "" {            ; 命令行设置 / 取消开机自启后退出（给安装脚本和测试用）
        ok := ToggleAutostart(gAutostart)
        ExitApp(ok ? 0 : 1)
    }
    OnExit(OnScriptExit)
    OnMessage(0x0011, OnQueryEndSession)   ; 关机 / 注销前把窗口还回去
    RefreshTray()
    RecoverFromState()
    OnMessage(0x404, OnTrayMsg)
    OnMessage(0x8001, OnOpenPickerMsg)   ; 测试用：向主窗口投递 WM_APP+1 = 打开"选择窗口"
    if !gStartup
        Notify("已运行：按 " HotkeyText(gCurHotkey) " 隐藏 / 恢复窗口")
}

ParseArgs() {
    global gCfgPath, gStartup, gAutostart
    gCfgPath := ""
    gStartup := false
    gAutostart := ""
    i := 1
    while i <= A_Args.Length {
        a := A_Args[i]
        if a = "--config" && i < A_Args.Length {
            gCfgPath := A_Args[i + 1]
            i += 2
        } else if SubStr(a, 1, 9) = "--config=" {
            gCfgPath := SubStr(a, 10)
            i += 1
        } else if a = "--startup" {
            gStartup := true
            i += 1
        } else if a = "--autostart" && i < A_Args.Length {
            v := StrLower(A_Args[i + 1])
            gAutostart := (v = "on" || v = "off") ? v : ""
            i += 2
        } else {
            i += 1
        }
    }
    if gCfgPath = ""
        gCfgPath := A_ScriptDir "\BossKey.ini"
}

;---------------------------------------------------------------------------
; 配置
;---------------------------------------------------------------------------
LoadConfig() {
    global gCfg, gCfgPath
    if !FileExist(gCfgPath) {
        cfgDir := ""
        SplitPath gCfgPath, , &cfgDir
        if cfgDir != "" && !DirExist(cfgDir)
            try DirCreate(cfgDir)
        try FileAppend(DefaultIni, gCfgPath, "UTF-16")   ; 带 BOM，记事本等工具才认中文
    }
    ini := Map()
    if FileExist(gCfgPath) {   ; 目录不可写等情况下生成失败，那就直接用默认值
        enc := ""
        try ini := ParseIni(ReadTextFile(gCfgPath, &enc))
    }
    cfg := {}
    cfg.Hotkey := Trim(GetIni(ini, "General", "Hotkey", DefHotkey))
    s := StrLower(Trim(GetIni(ini, "General", "Scope", "Both")))
    cfg.Scope := (s = "active" || s = "rules") ? s : "both"
    cfg.Method := (StrLower(Trim(GetIni(ini, "General", "Method", "Hide"))) = "minimize") ? "Minimize" : "Hide"
    cfg.Mute := IsOn(GetIni(ini, "General", "MuteOnHide", "1"))
    cfg.Notify := IsOn(GetIni(ini, "General", "Notify", "0"))
    cfg.Procs := SplitList(GetIni(ini, "Rules", "Processes", ""))
    cfg.Titles := SplitList(GetIni(ini, "Rules", "Titles", ""))
    cfg.Decoys := SplitList(GetIni(ini, "Decoy", "Target", ""))   ; 掩护窗口，| 分隔，可以写多个
    cfg.DecoyRun := Trim(GetIni(ini, "Decoy", "Run", ""))
    gCfg := cfg
    ApplyHotkey()
}

; 把整个文件读成文本，并通过 enc 告诉调用方它是用什么编码存的（UTF-16 / UTF-16BE / UTF-8 /
; UTF-8-RAW / CP0），写回时用 WriteTextFile 原样保持。启动时只读不写，不改用户的文件。
; BOM 优先；无 BOM 时在 UTF-8 和系统代码页之间挑"解得出中文"的那个。
; StrGet 的 Length 对多字节编码就是字节数（实测），所以一律传精确字节数：缓冲区没有 NUL 结尾也不会越界。
ReadTextFile(path, &enc) {
    enc := "CP0"
    buf := FileRead(path, "RAW")     ; 只有独立的 RAW 选项才返回 Buffer
    n := buf.Size
    if n = 0
        return ""                  ; 空文件：Length 为 0 的 StrGet 会一直读到 NUL，不能让它去读空缓冲区
    b0 := NumGet(buf, 0, "uchar")
    b1 := n > 1 ? NumGet(buf, 1, "uchar") : 0
    b2 := n > 2 ? NumGet(buf, 2, "uchar") : 0
    if b0 = 0xFF && b1 = 0xFE {
        enc := "UTF-16"
        return n < 4 ? "" : StrGet(buf.Ptr + 2, n // 2 - 1, "UTF-16")   ; 只有 BOM = 没有内容
    }
    if b0 = 0xFE && b1 = 0xFF {
        ; UTF-16 BE：StrGet 不认这种编码（CP1201 会报 Invalid Encoding），交换字节后按 LE 解
        enc := "UTF-16BE"
        cnt := n // 2 - 1
        if cnt < 1
            return ""
        le := SwapBytes(buf, 2, cnt)
        return StrGet(le.Ptr, cnt, "UTF-16")
    }
    if b0 = 0xEF && b1 = 0xBB && b2 = 0xBF {
        enc := "UTF-8"
        return n < 4 ? "" : StrGet(buf.Ptr + 3, n - 3, "UTF-8")
    }
    if IsEncoded(buf.Ptr, n, 65001) {
        text := StrGet(buf.Ptr, n, "UTF-8")
        ; 约 930 个常用汉字的 GBK 编码恰好也是合法 UTF-8（如"隆""楼"），所以"能按 UTF-8 解码"
        ; 不等于"就是 UTF-8"——解出来得有中文才算；否则看它是不是合法的本地编码，不是才按 UTF-8。
        if HasCJK(text) || !IsEncoded(buf.Ptr, n, DllCall("GetACP", "uint")) {
            enc := "UTF-8-RAW"
            return text
        }
    }
    return StrGet(buf.Ptr, n, "CP0")
}

; 把 buf 里从第 off 个字节起的 units 个 UTF-16 单元逐个交换高低字节（BE ↔ LE），放进新 Buffer 返回
SwapBytes(buf, off, units) {
    out := Buffer(units * 2)
    loop units {
        v := NumGet(buf, off + (A_Index - 1) * 2, "ushort")
        NumPut("ushort", (v >> 8) | ((v << 8) & 0xFF00), out, (A_Index - 1) * 2)
    }
    return out
}

; 按 enc（ReadTextFile 给出的那几种）和换行风格 eol 把文本写回 path。
; 先写临时文件再替换：中途出错不会留下半截配置。
WriteTextFile(path, text, enc, eol) {
    text := StrReplace(text, "`r`n", "`n")      ; 先统一成 LF 再按目标风格输出：传进来的文本用哪种换行都行
    if eol = "`r`n"
        text := StrReplace(text, "`n", "`r`n")
    tmp := path ".tmp"
    try FileDelete(tmp)
    if enc = "UTF-16BE" {
        cnt := StrPut(text, "UTF-16")            ; 含结尾 NUL 的字符数
        le := Buffer(cnt * 2)
        StrPut(text, le, "UTF-16")
        f := FileOpen(tmp, "w")                  ; 二进制写：BOM 自己放，高字节在前
        f.WriteUChar(0xFE), f.WriteUChar(0xFF)
        f.RawWrite(SwapBytes(le, 0, cnt - 1))
    } else {
        f := FileOpen(tmp, "w", enc)             ; UTF-16 / UTF-8 带 BOM；UTF-8-RAW 不带；CP0 = 系统代码页
        f.Write(text)
    }
    f.Close()
    FileMove(tmp, path, 1)
}

; 在内存里的 ini 文本中，把 [sec] 节的 key 设成 value：已有的那一行就地改值；没有就在节内补一行；
; 连节都没有就在正文后面补一个节。其它内容（注释、空行、别的键）原样保留。
IniSetText(text, sec, key, value, eol) {
    lines := StrSplit(StrReplace(text, "`r`n", "`n"), "`n")
    n := lines.Length
    start := 0
    loop n {
        t := Trim(lines[A_Index])
        if SubStr(t, 1, 1) = "[" && SubStr(t, -1) = "]" && Trim(SubStr(t, 2, StrLen(t) - 2)) = sec {
            start := A_Index
            break
        }
    }
    if start {
        end := n + 1
        i := start + 1
        while i <= n {
            t := Trim(lines[i])
            if SubStr(t, 1, 1) = "[" && SubStr(t, -1) = "]" {
                end := i                        ; 下一个节的开始
                break
            }
            i += 1
        }
        keyLine := 0
        i := start + 1
        while i < end {
            t := Trim(lines[i])
            if SubStr(t, 1, 1) != ";" {
                p := InStr(t, "=")
                if p && Trim(SubStr(t, 1, p - 1)) = key {
                    keyLine := i
                    break
                }
            }
            i += 1
        }
        if keyLine {
            lines[keyLine] := key "=" value
        } else {
            ins := end                          ; 插在节内最后一个非空行之后，节尾的空行留着
            while ins > start + 1 && Trim(lines[ins - 1]) = ""
                ins -= 1
            lines.InsertAt(ins, key "=" value)
        }
    } else {
        while lines.Length && Trim(lines[lines.Length]) = ""
            lines.Pop()                       ; 末尾的空行先收起来，节写在正文后面，最后只留一个
        lines.Push("[" sec "]", key "=" value, "")
    }
    out := ""
    for i, l in lines
        out .= (i > 1 ? eol : "") l
    return out
}

JoinList(arr) {
    s := ""
    for v in arr
        s .= (A_Index > 1 ? "|" : "") v
    return s
}

IsEncoded(ptr, n, cp) => DllCall("MultiByteToWideChar", "uint", cp, "uint", 8, "ptr", ptr, "int", n, "ptr", 0, "int", 0, "int") != 0

HasCJK(s) {
    loop Parse, s {
        c := Ord(A_LoopField)
        if (c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3000 && c <= 0x303F) || (c >= 0xFF00 && c <= 0xFFEF)
            return true
    }
    return false
}

; 极简 ini 解析 -> {节名: {键: 值}}。整行注释忽略；值原样保留（不剥行内分号，关键字里可以有分号）。
ParseIni(text) {
    data := Map()
    sec := ""
    Loop Parse, text, "`n", "`r" {
        line := Trim(A_LoopField)
        if line = "" || SubStr(line, 1, 1) = ";"
            continue
        if SubStr(line, 1, 1) = "[" && SubStr(line, -1) = "]" {
            sec := Trim(SubStr(line, 2, StrLen(line) - 2))
            if !data.Has(sec)
                data[sec] := Map()
            continue
        }
        p := InStr(line, "=")
        if !p || sec = ""
            continue
        data[sec][Trim(SubStr(line, 1, p - 1))] := Trim(SubStr(line, p + 1))
    }
    return data
}

; 缺失 / 为空的键回退默认值（与 IniRead 带 Default 时的行为一致）
GetIni(ini, sec, key, def) {
    if IsObject(ini) && ini.Has(sec) && ini[sec].Has(key) {
        v := ini[sec][key]
        if v != ""
            return v
    }
    return def
}

ApplyHotkey() {
    global gCfg, gCurHotkey, gHotkeyOn
    hk := gCfg.Hotkey
    ok := RegisterHotkey(hk)
    if !ok {
        hk := DefHotkey
        ok := RegisterHotkey(hk)
    }
    if !ok {
        Notify("热键注册失败，请用托盘图标左键单击来隐藏 / 恢复")
    } else if hk != gCfg.Hotkey {
        Notify("配置里的热键 " gCfg.Hotkey " 无效，已改用默认热键 " HotkeyText(hk))
    }
    gCfg.Hotkey := hk
    gCurHotkey := hk
    if !gHotkeyOn
        Hotkey(hk, "Off")
}

; 注册（或替换）热键。返回是否成功。
RegisterHotkey(hk) {
    global gCurHotkey
    if gCurHotkey != ""
        try Hotkey(gCurHotkey, "Off")
    try {
        Hotkey(hk, OnHotkey, "On")
        return true
    }
    return false
}

; 热键专用入口：执行完等主键松开。否则按住不放时，系统的按键自动重复会连续触发，
; 窗口在"藏 / 恢复"之间来回闪。
OnHotkey(hk) {
    BossToggle()
    try KeyWait(MainKeyOf(hk), "T 3")   ; 兜住怪异的键名：切换已经做完，等不等得到都不该报错
}

; 已藏的窗口、静音标志都留着；新配置只影响之后的隐藏（每条窗口记录自带 method）
ReloadConfig(*) {
    global
    LoadConfig()
    RefreshTray()
    Notify("配置已重载，当前热键 " HotkeyText(gCurHotkey))
}

EditConfig(*) {
    global gCfgPath
    try {
        Run('notepad.exe "' gCfgPath '"')
        return
    }
    try Run('"' gCfgPath '"')   ; 记事本不可用时，退回系统默认的文本编辑器
}

SplitList(s) {
    out := []
    for part in StrSplit(s, "|") {
        part := Trim(part)
        if part != ""
            out.Push(part)
    }
    return out
}

IsOn(v) => (Trim(v) = "1")

HotkeyText(hk) {
    out := ""
    pos := 1
    loop {
        c := SubStr(hk, pos, 1)
        if c = "^"
            out .= "Ctrl+"
        else if c = "!"
            out .= "Alt+"
        else if c = "+"
            out .= "Shift+"
        else if c = "#"
            out .= "Win+"
        else if c != "~" && c != "$" && c != "*"   ; ~ / $ / * 是修饰前缀，不显示
            break                                   ; 其余字符 = 主键开始
        pos += 1
    }
    key := MainKeyOf(hk)
    text := StrUpper(SubStr(key, 1, 1)) SubStr(key, 2)   ; v2.0 没有 StrTitle，自己首字母大写
    if InStr(hk, "&") {                                   ; 自定义组合 "a & b"：两个键都显示
        a := Trim(SubStr(hk, 1, InStr(hk, "&") - 1))
        return StrUpper(SubStr(a, 1, 1)) SubStr(a, 2) " & " text
    }
    if RegExMatch(hk, "i)\s+up$")
        text .= "（松开时）"
    return out text
}

; 热键定义里的主键：去掉 ^!+#~$* 前缀；"x Up"（松开才触发）去掉 Up——触发时键已经松开了；
; 自定义组合 "a & b" 取后面的 b
MainKeyOf(hk) {
    key := RegExReplace(hk, "^[~$*^!+#]+")
    key := RegExReplace(key, "i)\s+up$")
    if InStr(key, "&")
        key := Trim(SubStr(key, InStr(key, "&") + 1))
    return key
}

;---------------------------------------------------------------------------
; 核心：隐藏 / 恢复
;---------------------------------------------------------------------------
BossToggle(*) {
    global gHidden
    if gHidden.Count
        RestoreAll()
    else
        HideNow()
}

HideNow() {
    global gCfg, gHidden
    result := {Text: ""}
    Critical                 ; 藏到一半不能被下一次热键/托盘点击插进来
    try result := HideNowCore()
    finally {
        SyncState()          ; 中途出错，也已经把藏好的窗口记下来了
        Critical "Off"
    }
    if gHidden.Count
        ShowDecoy()          ; 放在 Critical 之外：里面要激活窗口、可能启动程序
    if gCfg.Notify && result.Text != ""
        Notify(result.Text)
}

HideNowCore() {
    global gCfg, gHidden, gLastActive, gMutedByUs, gCurHotkey
    wins := []                ; 待隐藏窗口，保持收集顺序
    seen := Map()
    active := WinExist("A")
    scope := gCfg.Scope
    if (scope = "active" || scope = "both") && active && CanHide(active, true) && !IsDecoy(active) {
        wins.Push(active)
        seen[active] := true
    }
    if scope = "rules" || scope = "both" {
        for h in WinGetList() {   ; DetectHiddenWindows 关着，这里只有可见窗口
            if seen.Has(h) || !CanHide(h, false) || IsDecoy(h)
                continue
            if MatchesRules(h) {
                wins.Push(h)
                seen[h] := true
            }
        }
    }
    if !wins.Length
        return {Text: "没有可隐藏的窗口"}
    hidden := 0
    failed := 0
    for h in wins {
        info := ""
        try info := HideOne(h)
        if IsObject(info) {
            gHidden[h] := info
            hidden += 1
        } else {
            failed += 1            ; 典型原因：目标窗口以更高权限运行
        }
    }
    if !hidden
        return {Text: failed " 个窗口无法隐藏（可能以更高权限运行）"}
    gLastActive := gHidden.Has(active) ? active : 0
    if gCfg.Mute && !gMutedByUs {
        try {
            if !SoundGetMute() {
                SoundSetMute(true)
                gMutedByUs := true
            }
        }
    }
    return {Text: "已隐藏 " hidden " 个窗口，再按 " HotkeyText(gCurHotkey) " 恢复" (failed ? "（" failed " 个失败）" : "")}
}

; 藏一个窗口并验证结果。成功返回记录 {pid, method, iconic}，失败返回 ""。
HideOne(h) {
    global gCfg
    pid := WinGetPID(h)
    iconic := DllCall("IsIconic", "ptr", h) ? true : false
    DllCall("ShowWindow", "ptr", h, "int", gCfg.Method = "Minimize" ? 7 : 0)
    ok := gCfg.Method = "Minimize" ? DllCall("IsIconic", "ptr", h) : !DllCall("IsWindowVisible", "ptr", h)
    return ok ? {pid: pid, method: gCfg.Method, iconic: iconic} : ""
}

; quiet：退出前 / 关机前的恢复不弹提示。返回需要重新激活的窗口（0 = 没有）。
RestoreAll(quiet := false) {
    global gCfg
    last := 0
    Critical
    try last := RestoreAllCore()
    finally {
        SyncState()          ; 没还回去的窗口仍留在状态文件里，下次启动自愈时再试
        Critical "Off"
    }
    if last
        Activate(last)       ; 放在 Critical 之外：激活过程要等待、会检查消息
    if gCfg.Notify && !quiet
        Notify("已恢复全部窗口")
}

RestoreAllCore() {
    global gHidden, gLastActive, gMutedByUs
    last := gLastActive
    items := []
    for h, info in gHidden
        if h != last
            items.Push({h: h, info: info})
    ; 原活动窗口放最后处理，其它窗口用不激活的方式显示；一个窗口出错不连累其余窗口
    for it in items {
        try ShowBack(it.h, it.info)
    }
    ok := false
    if last {
        try ok := ShowBack(last, gHidden[last])
    }
    if gMutedByUs {
        try SoundSetMute(false)
        gMutedByUs := false
    }
    gHidden.Clear()
    gLastActive := 0
    return ok ? last : 0
}

; 按记录的方式把窗口显示回来。返回窗口是否仍有效。
ShowBack(h, info) {
    if !DllCall("IsWindow", "ptr", h)
        return false
    cur := 0
    try cur := WinGetPID(h)
    if cur != info.pid            ; 句柄已被别的进程复用
        return false
    if info.method = "Minimize" {
        if !info.iconic           ; 本来就最小化的不动，别把它弹出来
            DllCall("ShowWindow", "ptr", h, "int", 4)      ; SW_SHOWNOACTIVATE：还原到最小化前状态
    } else {
        DllCall("ShowWindow", "ptr", h, "int", 8)          ; SW_SHOWNA：显示但保持最小化状态
    }
    return true
}

; 把窗口切到前台。热键线程、托盘线程都不一定有前台权限，被系统拒绝时
; 把自己的输入队列挂到当前前台线程上再试一次。返回是否成功。
Activate(h) {
    try WinActivate(h)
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
    Sleep 50
    return WinExist("A") = h
}

; 内存状态 -> 状态文件 + 托盘（图标、悬停提示、菜单）。状态只在 gHidden 里，这里统一落盘。
SyncState() {
    global gHidden, gStatePath, gMutedByUs
    if gHidden.Count {
        ; 首行 state <自开机毫秒数> <是否由本工具静音>。恢复时据此识别"中间重启过"和残留的静音。
        text := "state " BootTick() " " (gMutedByUs ? 1 : 0) "`n"
        for h, info in gHidden
            text .= h " " info.pid " " info.method " " (info.iconic ? 1 : 0) "`n"
        try FileDelete(gStatePath)
        try FileAppend(text, gStatePath)
    } else {
        try FileDelete(gStatePath)
    }
    RefreshTray()
}

BootTick() => DllCall("GetTickCount64", "int64")

; 上次异常退出（崩溃/被强杀）后，把状态文件里仍有效的窗口找回来
RecoverFromState() {
    global gStatePath
    if !FileExist(gStatePath)
        return
    text := ""
    try text := FileRead(gStatePath)
    try FileDelete(gStatePath)
    if text = ""
        return
    tickRec := -1
    wasMuted := false
    recs := []
    for line in StrSplit(text, "`n", "`r") {
        f := StrSplit(Trim(line), " ", " ")
        if f.Length < 2
            continue
        if f[1] = "state" {
            try {
                tickRec := Integer(f[2])
                wasMuted := f.Length >= 3 && f[3] = "1"
            }
            continue
        }
        rec := ""
        try rec := ParseStateLine(line)
        if IsObject(rec)
            recs.Push(rec)
    }
    if tickRec > BootTick() {       ; 记录值比现在还大 = 写入之后机器重启过，句柄已无意义
        if wasMuted
            UnmuteIfMuted()
        return
    }
    restored := 0
    for rec in recs {
        shown := false
        try shown := ShowBack(rec.h, rec.info)
        if shown
            restored += 1
    }
    if wasMuted
        UnmuteIfMuted()
    if restored
        Notify("上次未正常退出，已找回 " restored " 个被隐藏的窗口")
}

UnmuteIfMuted() {
    try {
        if SoundGetMute()
            SoundSetMute(false)
    }
}

; 状态文件一行 "hwnd pid method iconic" -> {h, info}；格式不对返回 ""
ParseStateLine(line) {
    f := StrSplit(Trim(line), " ", " ")
    if f.Length < 2
        return ""
    h := Integer(f[1])
    pid := Integer(f[2])
    method := (f.Length >= 3 && f[3] = "Minimize") ? "Minimize" : "Hide"
    iconic := f.Length >= 4 && f[4] = "1"
    return {h: h, info: {pid: pid, method: method, iconic: iconic}}
}

;---------------------------------------------------------------------------
; 窗口判定
;---------------------------------------------------------------------------
; 系统外壳窗口是可见的顶层窗口，绝不能藏
CanHide(h, asActive) {
    global gMyPid
    if !DllCall("IsWindowVisible", "ptr", h)
        return false
    cls := ""
    title := ""
    pid := 0
    try {
        cls := WinGetClass(h)
        title := WinGetTitle(h)
        pid := WinGetPID(h)
    } catch TargetError {
        return false                ; 收集与查询之间窗口被关了
    }
    ; 任务栏、桌面，以及 Win10 各种系统界面（开始菜单、音量/日历弹窗等）的宿主窗口
    static shellClasses := ["Shell_TrayWnd", "Shell_SecondaryTrayWnd", "Progman", "WorkerW"]
    static shellPrefixes := ["Windows.UI.Core.CoreWindow", "Xaml_", "Shell_"]
    for c in shellClasses
        if cls = c
            return false
    for p in shellPrefixes
        if SubStr(cls, 1, StrLen(p)) = p
            return false
    if pid = gMyPid                 ; 自己的窗口（含错误提示框）不藏
        return false
    if !asActive && title = ""      ; 按规则批量藏时跳过无标题的工具窗口
        return false
    cloaked := 0
    if DllCall("dwmapi\DwmGetWindowAttribute", "ptr", h, "int", 14, "int*", &cloaked, "int", 4) = 0 && cloaked
        return false                ; 被 DWM 隐藏的窗口（如已挂起的商店应用）
    return true
}

; 一条规则是按程序还是按标题：以 .exe 结尾（忽略大小写）按进程名精确比，否则按"标题包含"
RuleKind(rule) => RegExMatch(rule, "i)\.exe$") ? "proc" : "title"

; 按配置里的规则判定一个窗口该藏还是该显示。返回 {act: "hide" / "show" / "none", kind, rule}，
; kind / rule 是最终起决定作用的那条规则——"选择窗口"界面靠它显示现状、增删规则。
; 更具体的规则优先：按标题的优先于按程序的；同为按标题（或同为按程序）时"显示"优先于"隐藏"。
RuleFor(proc, title) {
    global gCfg
    for e in gCfg.Decoys
        if RuleKind(e) = "title" && InStr(title, e)
            return {act: "show", kind: "title", rule: e}
    for t in gCfg.Titles
        if InStr(title, t)
            return {act: "hide", kind: "title", rule: t}
    for e in gCfg.Decoys
        if RuleKind(e) = "proc" && proc = e
            return {act: "show", kind: "proc", rule: e}
    for p in gCfg.Procs
        if proc = p
            return {act: "hide", kind: "proc", rule: p}
    return {act: "none", kind: "title", rule: title}
}

; 同上，但参数是窗口句柄；窗口已经不在了就当"没有规则管它"
RuleInfo(h) {
    try return RuleFor(WinGetProcessName(h), WinGetTitle(h))
    catch TargetError
        return {act: "none", kind: "title", rule: ""}
}

MatchesRules(h) => RuleInfo(h).act = "hide"
IsDecoy(h) => RuleInfo(h).act = "show"

; 隐藏后把掩护窗口放到前面（按配置顺序找第一个开着的）；都没有就按配置启动一个
ShowDecoy() {
    global gCfg, gHidden
    if !gCfg.Decoys.Length
        return
    wins := WinGetList()
    for e in gCfg.Decoys {
        byProc := RuleKind(e) = "proc"
        for h in wins {
            if gHidden.Has(h) || !CanHide(h, false)
                continue
            hit := false
            try hit := byProc ? (WinGetProcessName(h) = e) : (InStr(WinGetTitle(h), e) != 0)
            if hit {
                Activate(h)
                return
            }
        }
    }
    if gCfg.DecoyRun != ""
        try Run(gCfg.DecoyRun)
}

;---------------------------------------------------------------------------
; "选择窗口"界面：列出当前打开的窗口，逐个指定 藏 / 显示 / 不管，保存后写回配置并立即生效
;---------------------------------------------------------------------------
; 每行的状态 state := {act, kind, rule, cand}
;   act  ∈ none（不管）/ hide（隐藏）/ show（显示它）
;   kind ∈ title（标题包含 rule）/ proc（整个程序，rule = 进程名）
;   cand = "标题包含"要用的关键字（可编辑），kind = proc 时先留着，切回 title 时用
; 行里的 old = 按当前配置起决定作用的那条规则，new = 用户改成的样子。保存时 old ≠ new 就删旧加新。
ShowPicker(*) {
    global gPick
    if IsObject(gPick) {
        try WinActivate(gPick.gui.Hwnd)       ; 已经开着：切过去就行
        return
    }
    gPick := PickCreate()
}

OnOpenPickerMsg(wParam, lParam, msg, hwnd) {
    if hwnd != A_ScriptHwnd
        return false
    ShowPicker()
    return true
}

PickCreate() {
    p := {rows: [], cur: 0, loading: false}
    g := Gui("+MinSize", "选择窗口")
    p.gui := g
    g.OnEvent("Close", (*) => PickTeardown())
    g.OnEvent("Escape", (*) => PickClose())
    g.Add("Text", "xm ym", "打开的窗口（先选中一行，再选处理方式）：")
    lv := g.Add("ListView", "xm w660 r14 Grid NoSortHdr -Multi", ["窗口标题", "程序", "处理方式"])
    lv.ModifyCol(1, 400), lv.ModifyCol(2, 150), lv.ModifyCol(3, 90)
    ; ItemSelect 传 3 个参数（控件、行号、是否选中），回调必须都接得下。取消选中的那次不处理。
    lv.OnEvent("ItemSelect", (c, row, selected) => (selected ? PickRowSelected(row) : 0))
    p.lv := lv
    p.info := g.Add("Text", "xm w660", "选中：")     ; 列里的标题是截断的，这里显示完整的
    g.Add("Text", "xm Section", "处理方式：")
    p.rNone := g.Add("Radio", "x+20 ys", "不管")
    p.rHide := g.Add("Radio", "x+20 ys", "隐藏")
    p.rShow := g.Add("Radio", "x+20 ys", "显示它（不藏，藏完后切到它）")
    p.kProc := g.Add("Radio", "xs+120 y+12 Group", "整个程序")
    p.kTitle := g.Add("Radio", "x+20 yp", "标题包含：")     ; yp = 和上一行控件同一高度
    p.kw := g.Add("Edit", "x+8 yp w340")
    p.rNone.OnEvent("Click", (*) => PickSet("none"))
    p.rHide.OnEvent("Click", (*) => PickSet("hide"))
    p.rShow.OnEvent("Click", (*) => PickSet("show"))
    p.kProc.OnEvent("Click", (*) => PickKind("proc"))
    p.kTitle.OnEvent("Click", (*) => PickKind("title"))
    p.kw.OnEvent("Change", (*) => PickKeywordChanged())
    g.Add("Text", "xm w660", "快捷键：↑↓ 选窗口；N 不管、H 隐藏、S 显示它；P 在“整个程序 / 标题包含”间切换；"
        . "F5 刷新；Enter 保存；Esc 取消。选“隐藏”的窗口以后按热键就会藏，选“显示它”的不会被藏。")
    btn := g.Add("Button", "xm y+10 w100 Default", "保存")
    btn.OnEvent("Click", PickSave)
    btn := g.Add("Button", "x+10 w100", "取消")
    btn.OnEvent("Click", (*) => PickClose())
    btn := g.Add("Button", "x+10 w100", "刷新")
    btn.OnEvent("Click", (*) => PickRefresh())
    PickFill(p)
    g.Show()
    PickHotkeys(true)
    return p
}

PickCopy(s, title) => ({act: s.act, kind: s.kind, rule: s.rule, cand: s.kind = "title" ? s.rule : title})
PickShort(title) => StrLen(title) > 70 ? SubStr(title, 1, 69) "…" : title

; 列里显示的处理方式文字
PickText(n) {
    if n.act = "none"
        return "不管"
    return (n.act = "hide" ? "隐藏" : "显示它") (n.kind = "proc" ? "（整个程序）" : "（标题包含）")
}

; 重新列出当前打开的窗口。还没保存的改动按窗口句柄带过来（刷新时窗口还在就别丢）。
PickFill(p) {
    pending := Map()
    for r in p.rows
        pending[r.h] := r.new
    p.rows := []
    p.cur := 0
    p.lv.Delete()
    for h in WinGetList() {
        if !CanHide(h, false)
            continue
        proc := "", title := ""
        try {
            proc := WinGetProcessName(h)
            title := WinGetTitle(h)
        } catch TargetError {
            continue
        }
        old := RuleFor(proc, title)
        new := pending.Has(h) ? pending[h] : PickCopy(old, title)
        p.rows.Push({h: h, title: title, proc: proc, old: old, new: new})
        p.lv.Add(, PickShort(title), proc, PickText(new))
    }
    if p.rows.Length {
        p.cur := 1
        p.lv.Modify(1, "Select Focus")     ; 窗口显示前做的选中不会触发 ItemSelect，所以紧接着显式载入第一行
        PickLoadControls(p)
    }
}

PickRowSelected(row) {
    global gPick
    p := gPick
    if !IsObject(p) || row < 1 || row > p.rows.Length
        return
    p.cur := row
    PickLoadControls(p)
}

; 把选中行的状态写回下面的单选按钮和关键字框（程序赋值不会触发 Change 事件，loading 只是双保险）
PickLoadControls(p) {
    r := p.rows[p.cur]
    n := r.new
    p.info.Value := "选中：" r.title "（" r.proc "）"
    p.loading := true
    p.rNone.Value := n.act = "none"
    p.rHide.Value := n.act = "hide"
    p.rShow.Value := n.act = "show"
    p.kProc.Value := n.kind = "proc"
    p.kTitle.Value := n.kind = "title"
    p.kw.Value := n.kind = "title" ? n.rule : n.cand
    p.loading := false
}

PickShowRow(p) {
    r := p.rows[p.cur]
    p.lv.Modify(p.cur, , PickShort(r.title), r.proc, PickText(r.new))
}

; 把选中行的处理方式设为 act。单选按钮和快捷键 N / H / S 都走这里。
PickSet(act) {
    global gPick
    p := gPick
    if !IsObject(p) || !p.cur || p.loading
        return
    n := p.rows[p.cur].new
    if n.act = act
        return
    n.act := act
    PickLoadControls(p)
    PickShowRow(p)
}
PickSetNone(*) => PickSet("none")
PickSetHide(*) => PickSet("hide")
PickSetShow(*) => PickSet("show")

; 切换选中行的匹配方式。切到"标题包含"时关键字取输入框里的内容；
; 此时若还是"不管"，顺带设为"隐藏"（用户显然是要给这个窗口定规则）
PickKind(kind) {
    global gPick
    p := gPick
    if !IsObject(p) || !p.cur || p.loading
        return
    r := p.rows[p.cur]
    n := r.new
    if n.kind = kind
        return
    if kind = "title" {
        n.cand := Trim(p.kw.Value) = "" ? r.title : Trim(p.kw.Value)
        n.rule := n.cand
    } else {
        n.rule := r.proc
    }
    n.kind := kind
    if n.act = "none"
        n.act := "hide"
    PickLoadControls(p)
    PickShowRow(p)
}

PickToggleKind(*) {
    global gPick
    if !IsObject(gPick) || !gPick.cur
        return
    PickKind(gPick.rows[gPick.cur].new.kind = "proc" ? "title" : "proc")
}

PickKeywordChanged(*) {
    global gPick
    p := gPick
    if !IsObject(p) || !p.cur || p.loading
        return
    r := p.rows[p.cur]
    n := r.new
    n.cand := Trim(p.kw.Value)
    if n.kind != "title"
        return                              ; "整个程序"模式下输入框只是候选关键字
    n.rule := n.cand
    if n.act = "none" {
        n.act := "hide"
        PickLoadControls(p)
    }
    PickShowRow(p)
}

; 保存：把改过的行 old → new 的变化折算成规则的增删，写回配置，重载后立即生效。
; 改了哪一行，就换掉原来管着它的那条规则——靠这条规则的其它窗口也跟着变（改成"不管" = 只删不加）。
; 没改的行一律不动、也不替它补规则：否则同规则的另一个窗口会把刚换掉的旧规则原样加回去，改动等于没保存。
PickSave(*) {
    global gPick, gCfg
    p := gPick
    if !IsObject(p)
        return
    procs := gCfg.Procs.Clone()
    titles := gCfg.Titles.Clone()
    decoys := gCfg.Decoys.Clone()
    changed := false
    for r in p.rows {
        o := r.old
        n := r.new
        r.touched := false
        if n.act != "none" && n.rule = ""    ; 关键字被清空了：退回用窗口标题
            n.rule := n.kind = "proc" ? r.proc : r.title
        if o.act = n.act && o.kind = n.kind && o.rule = n.rule
            continue
        changed := true
        r.touched := true
        if o.act != "none"                   ; 先删掉原来管着这一行的规则
            PickListRemove(o.act = "show" ? decoys : (o.kind = "proc" ? procs : titles), o.rule)
    }
    for r in p.rows {
        if !r.touched
            continue
        n := r.new
        if n.act = "none"
            continue
        PickListAdd(n.act = "show" ? decoys : (n.kind = "proc" ? procs : titles), n.rule)
    }
    if !changed {
        PickClose()
        return
    }
    ; 要藏的窗口是靠规则识别的：隐藏范围若还是"仅当前窗口"，这些规则不会生效，替用户改成 Both
    newScope := (procs.Length || titles.Length) && gCfg.Scope = "active" ? "both" : ""
    if !SaveRules(procs, titles, decoys, newScope)
        return                              ; 写盘失败已经提示过；界面留着，可以再试或取消
    PickClose()
    LoadConfig()
    RefreshTray()
    Notify("已保存并生效：" titles.Length + procs.Length " 条隐藏规则、" decoys.Length " 个显示窗口"
        (newScope ? "（隐藏范围已改成 Both）" : ""))
}

; 从数组里删掉第一个等于 s 的元素（没有就不动）
PickListRemove(arr, s) {
    for i, v in arr {
        if v = s {
            arr.RemoveAt(i)
            return
        }
    }
}

; 数组里还没有 s 才追加
PickListAdd(arr, s) {
    for v in arr
        if v = s
            return
    arr.Push(s)
}

; 把三组规则写回配置文件。编码、换行、注释都保持原样；Scope 只在 newScope 非空时改。返回是否成功。
SaveRules(procs, titles, decoys, newScope) {
    global gCfgPath
    try {
        if FileExist(gCfgPath) {
            enc := ""
            text := ReadTextFile(gCfgPath, &enc)
        } else {
            text := DefaultIni                  ; 配置文件中途被删了：从默认内容出发
            enc := "UTF-16"
        }
        eol := InStr(text, "`r`n") ? "`r`n" : "`n"
        text := IniSetText(text, "Rules", "Processes", JoinList(procs), eol)
        text := IniSetText(text, "Rules", "Titles", JoinList(titles), eol)
        text := IniSetText(text, "Decoy", "Target", JoinList(decoys), eol)
        if newScope != ""
            text := IniSetText(text, "General", "Scope", "Both", eol)
        WriteTextFile(gCfgPath, text, enc, eol)
        return true
    } catch Error as e {
        Notify("保存配置失败：" e.Message)
        WriteLog("保存配置失败：" e.Message)
        return false
    }
}

PickClose() {
    global gPick
    if !IsObject(gPick)
        return
    g := gPick.gui           ; 先留住窗口：PickTeardown 会把 gPick 清掉
    PickTeardown()
    g.Destroy()
}

; 界面关掉后的收尾：关快捷键、清状态。用户点右上角的 X 也走到这里。
PickTeardown() {
    global gPick
    if !IsObject(gPick)
        return
    PickHotkeys(false)
    gPick := ""
}

PickRefresh(*) {
    global gPick
    if IsObject(gPick)
        PickFill(gPick)
}

; 界面开着时才启用的快捷键。字母键只在列表有焦点时生效（在关键字框里打字不受影响）。
; Enter 故意不挂钩："保存"按钮是 Default，焦点在列表 / 单选按钮 / 关键字框上时按 Enter 都会点它；
; 而关键字框里正在用输入法组字时，Enter 必须留给输入法去上屏——挂钩会抢在输入法前面把界面关掉，
; 用户打的字还没上屏，保存下来的还是旧关键字（探针实测：中文输入法开着时键入的字母全进组字串）。
PickHotkeys(on) {
    state := on ? "On" : "Off"
    HotIf PickListFocused
    Hotkey "n", PickSetNone, state
    Hotkey "h", PickSetHide, state
    Hotkey "s", PickSetShow, state
    Hotkey "p", PickToggleKind, state
    HotIf PickActive
    Hotkey "F5", PickRefresh, state
    HotIf
}

; 热键的生效条件：界面是活动窗口；列表（而不是关键字输入框）有焦点。
; HotIf 的回调必须能接 1 个参数（热键名），否则注册时报 Invalid callback function。
PickActive(hk := "") {
    global gPick
    return IsObject(gPick) && WinActive("ahk_id " gPick.gui.Hwnd)
}

PickListFocused(hk := "") {
    global gPick
    if !PickActive()
        return false
    try return ControlGetFocus("ahk_id " gPick.gui.Hwnd) = gPick.lv.Hwnd
    return false
}

;---------------------------------------------------------------------------
; 托盘
;---------------------------------------------------------------------------
; 图标来源：编译版用嵌在 exe 里的图标资源（101 空闲 / 102 隐藏中），脚本版用 icons\ 目录下的 .ico
TrayIcon(hidden) {
    if A_IsCompiled
        return {File: A_ScriptFullPath, Num: hidden ? -102 : -101}
    return {File: A_ScriptDir "\icons\" (hidden ? "boss-key-hidden.ico" : "boss-key.ico"), Num: 1}
}

; 状态变了之后重画托盘：图标、悬停提示、右键菜单（菜单首项的文字要跟着变）
RefreshTray() {
    global gHidden, gCurHotkey, gHotkeyOn, gCurIcon
    n := gHidden.Count
    hkText := HotkeyText(gCurHotkey)
    src := TrayIcon(n > 0)
    key := (A_IsCompiled ? "" : src.File) "|" src.Num
    if key != gCurIcon && (A_IsCompiled || FileExist(src.File)) {
        try TraySetIcon(src.File, src.Num)
        catch Error as e
            ; 不打断功能，但要留下证据：exe 里的图标资源缺失时会走到这里（实测抛 "Can't load icon."）
            WriteLog("托盘图标加载失败（" src.File " #" src.Num "）：" e.Message)
        gCurIcon := key
    }
    A_IconTip := n ? "BossKey：" n " 个窗口隐藏中，按 " hkText " 恢复"
        : "BossKey：按 " hkText " 隐藏 / 恢复窗口"
    A_TrayMenu.Delete()
    A_TrayMenu.Add(n ? "恢复全部（" n " 个窗口）" : "隐藏当前窗口", BossToggle)
    A_TrayMenu.Add("选择要藏 / 要显示的窗口…", ShowPicker)
    A_TrayMenu.Add()
    A_TrayMenu.Add("热键启用（" hkText "）", ToggleHotkey)
    if gHotkeyOn
        A_TrayMenu.Check("热键启用（" hkText "）")
    A_TrayMenu.Add("开机自启", MenuAutostart)
    if AutostartEnabled()
        A_TrayMenu.Check("开机自启")
    A_TrayMenu.Add()
    A_TrayMenu.Add("编辑配置", EditConfig)
    A_TrayMenu.Add("重载配置", ReloadConfig)
    A_TrayMenu.Add("关于 BossKey", ShowAbout)
    A_TrayMenu.Add()
    A_TrayMenu.Add("退出（先恢复所有窗口）", (*) => ExitApp())
}

; 左键单击 = 切换；右键菜单交给 AHK 默认处理。
; 关键：OnMessage 回调只要返回整数（包括 0 / false）就算"已答复"，AHK 的默认处理会被跳过——右键菜单就永远弹不出来。
; 所以要拦截时 return 0，要放行时是裸 return（空值），不能写 return false。
OnTrayMsg(wParam, lParam, msg, hwnd) {
    global gLastToggle
    if hwnd != A_ScriptHwnd
        return                     ; 不是我们的窗口：不表态，照常处理
    ev := lParam & 0xFFFF
    if ev = 0x202 {                ; WM_LBUTTONUP
        now := A_TickCount
        if !gLastToggle || now - gLastToggle >= 350 {
            gLastToggle := now
            SetTimer BossToggle, -1
        }
        return 0                   ; 吞掉左键抬起（否则它会走到默认处理）
    }
    if ev = 0x203                  ; WM_LBUTTONDBLCLK（默认会打开主窗口，我们不需要）
        return 0
    return                         ; 其余（右键等）交给 AHK 默认处理，右键菜单因此能弹出
}

ToggleHotkey(*) {
    global gCurHotkey, gHotkeyOn
    gHotkeyOn := !gHotkeyOn
    Hotkey(gCurHotkey, gHotkeyOn ? "On" : "Off")
    RefreshTray()
}

; 开机自启 = 在"启动"文件夹里放一个快捷方式。用户在 shell:startup 里看得见、删得掉。
AutostartLnk() => A_Startup "\BossKey.lnk"

; FileExist 返回的是属性字符串（如 "A"）而不是布尔值，直接拿去 = true 比较会得假，这里转成真正的布尔
AutostartEnabled() => FileExist(AutostartLnk()) != ""

MenuAutostart(*) {
    ToggleAutostart()
    RefreshTray()
}

; mode："on" 开 / "off" 关 / "" 切换。返回操作后的状态是否与要求一致。
ToggleAutostart(mode := "") {
    global gCfgPath
    lnk := AutostartLnk()
    want := mode = "on" ? true : mode = "off" ? false : !FileExist(lnk)
    if want && !FileExist(lnk) {
        if A_IsCompiled {
            target := A_ScriptFullPath
            args := "--startup"
            icon := ""
        } else {
            target := A_AhkPath
            args := '"' A_ScriptFullPath '" --startup'
            icon := A_ScriptDir "\icons\boss-key.ico"
        }
        if gCfgPath != A_ScriptDir "\BossKey.ini"
            args .= ' --config "' gCfgPath '"'
        try {
            FileCreateShortcut(target, lnk, A_ScriptDir, args, "老板键：一键隐藏 / 恢复窗口", icon)
            FileGetShortcut(lnk, &got)
            if got != target
                throw TargetError("快捷方式内容与预期不符", -1)
        } catch Error as e {
            Notify("写入开机自启失败：" e.Message)
        }
    } else if !want && FileExist(lnk) {
        try FileDelete(lnk)
        catch Error as e
            Notify("取消开机自启失败：" e.Message)
    }
    return AutostartEnabled() = want
}

ShowAbout(*) {
    global gCurHotkey, gCfgPath
    MsgBox "BossKey v1.0.0`n`n热键：" HotkeyText(gCurHotkey) "（" gCurHotkey "）`n"
        . "托盘左键单击：隐藏 / 恢复`n`n配置文件：`n" gCfgPath, AppTitle
}

Notify(text) {
    TrayTip(text, AppTitle, "Iconi Mute")
}

;---------------------------------------------------------------------------
; 退出、关机与错误
;---------------------------------------------------------------------------
; 任何原因退出前都把窗口还回去。OnExit 线程里一旦出错脚本会直接终止，所以整段兜住；
; 没还回去的窗口仍留在状态文件里，下次启动自愈。
OnScriptExit(reason, code) {
    global gHidden
    Critical "Off"
    if gHidden.Count
        try RestoreAll(true)
    return 0
}

; 关机 / 注销前先还回去（系统只给约 5 秒）。不返回整数 = 消息继续交给 AHK 正常处理
; （AHK 自己随后会以 Logoff / Shutdown 为由调用 OnExit，那时已无窗口可还）。
OnQueryEndSession(wParam, lParam, msg, hwnd) {
    global gHidden
    Critical "Off"
    if gHidden.Count
        try RestoreAll(true)
}

; 出错只记日志 + 托盘提示，不弹模态框——老板键不该在最要紧的时候弹出 AutoHotkey 的报错窗口
OnScriptError(err, mode) {
    global gLogPath
    WriteLog("[" mode "] " err.Message "`n  at " err.File ":" err.Line "`n  " err.Stack "`n")
    try Notify("遇到错误，已记入日志：`n" gLogPath)
    return 1
}

; 追加写一段到日志，超过 1MB 就从头再来。任何失败都吞掉——日志本身不能成为新的故障源。
WriteLog(text) {
    global gLogPath
    try {
        if FileExist(gLogPath) && FileGetSize(gLogPath) > 1048576
            FileDelete(gLogPath)
        FileAppend(A_Now " " text "`n", gLogPath, "UTF-8")
    }
}

Main()
