param(
    [switch]$Restore,
    [string]$MuMuDir,
    [string]$Device,
    [string]$Package = "com.chaoxing.mobile",
    [string]$Translator = "38816"
)

$ErrorActionPreference = "Stop"

function Write-Info([string]$msg) { Write-Host "[INFO] $msg" -ForegroundColor Cyan }
function Write-Ok([string]$msg)   { Write-Host "[ OK ] $msg" -ForegroundColor Green }
function Write-Warn([string]$msg) { Write-Host "[WARN] $msg" -ForegroundColor Yellow }
function Write-Err([string]$msg)  { Write-Host "[FAIL] $msg" -ForegroundColor Red }

function Find-MuMuTools([string]$HintDir) {
    $candidates = New-Object System.Collections.Generic.List[string]
    if ($HintDir -and (Test-Path $HintDir)) { $candidates.Add($HintDir) }

    # 1. From running MuMu processes
    $procs = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^MuMu(NxDevice|NxMain|NxService)|^Nemu' }
    foreach ($p in $procs) {
        try {
            if ($p.Path) {
                $dir = Split-Path -Parent $p.Path
                for ($i = 0; $i -lt 4 -and $dir; $i++) {
                    $candidates.Add($dir)
                    $dir = Split-Path -Parent $dir
                }
            }
        } catch {}
    }

    # 2. From Windows Uninstall Registry
    $regRoots = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*"
    )
    foreach ($root in $regRoots) {
        Get-ItemProperty $root -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match 'MuMu' } | ForEach-Object {
            if ($_.InstallLocation -and (Test-Path $_.InstallLocation)) { $candidates.Add($_.InstallLocation) }
            if ($_.UninstallString) {
                $uPath = ($_.UninstallString -replace '"','').Trim()
                if ($uPath -match '^([A-Za-z]:\\[^/]+?\.exe)') {
                    $d = Split-Path -Parent $matches[1]
                    if (Test-Path $d) { $candidates.Add($d) }
                }
            }
        }
    }

    # 3. Common installation directories
    $commonPatterns = @(
        "C:\Program Files\Netease\MuMu*",
        "D:\Program Files\Netease\MuMu*",
        "C:\MuMuPlayer*",
        "D:\MuMuPlayer*",
        "E:\MuMuPlayer*"
    )
    foreach ($pat in $commonPatterns) {
        Get-Item $pat -ErrorAction SilentlyContinue | ForEach-Object { $candidates.Add($_.FullName) }
    }

    $uniqueDirs = $candidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -Unique
    $adbPath = $null
    $mgrPath = $null

    foreach ($root in $uniqueDirs) {
        if (-not $mgrPath) {
            $m = Get-ChildItem -Path $root -Filter "MuMuManager.exe" -Recurse -Depth 3 -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($m) { $mgrPath = $m.FullName }
        }
        if (-not $adbPath) {
            $preferred = Join-Path $root "nx_device\12.0\shell\adb.exe"
            if (Test-Path $preferred) {
                $adbPath = $preferred
            } else {
                $a = Get-ChildItem -Path $root -Filter "adb.exe" -Recurse -Depth 4 -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($a) { $adbPath = $a.FullName }
            }
        }
        if ($adbPath -and $mgrPath) { break }
    }

    if (-not $adbPath) {
        $globalAdb = Get-Command adb.exe -ErrorAction SilentlyContinue
        if ($globalAdb) { $adbPath = $globalAdb.Source }
    }

    return @{ Adb = $adbPath; Manager = $mgrPath }
}

function Invoke-AdbSu([string]$Adb, [string]$Serial, [string]$ScriptText) {
    $unixScript = ($ScriptText -replace "`r`n", "`n")
    $out = $unixScript | & $Adb -s $Serial shell su 2>&1
    return $out
}

Write-Host "============================================================" -ForegroundColor DarkCyan
Write-Host "  MuMu 12 (Android 12) 学习通登录白屏闪退一键修复工具" -ForegroundColor White
Write-Host "============================================================" -ForegroundColor DarkCyan

$tools = Find-MuMuTools -HintDir $MuMuDir
$adb = $tools.Adb
$mgr = $tools.Manager

if (-not $adb -or -not (Test-Path $adb)) {
    Write-Err "未找到 adb.exe。请确认已安装 MuMu 模拟器，或使用 -MuMuDir 参数指定安装目录。"
    exit 1
}
Write-Info "ADB: $adb"

$serial = $Device
if (-not $serial) {
    if ($mgr -and (Test-Path $mgr)) {
        Write-Info "正在通过 MuMuManager 查询运行中的模拟器实例..."
        $rawJson = (& $mgr info -v all 2>$null) -join "`n"
        $running = @()
        try {
            $obj = $rawJson | ConvertFrom-Json
            foreach ($prop in $obj.PSObject.Properties) {
                $v = $prop.Value
                if ($v.is_android_started -eq $true -and $v.adb_host_ip -and $v.adb_port) {
                    $running += [PSCustomObject]@{
                        Index = $v.index
                        Name  = $v.name
                        Ver   = $v.android_version
                        Addr  = "$($v.adb_host_ip):$($v.adb_port)"
                    }
                }
            }
        } catch {
            Write-Warn "解析 MuMuManager 输出失败，尝试直接检测 ADB 设备..."
        }

        if ($running.Count -eq 1) {
            $serial = $running[0].Addr
            Write-Info "检测到运行中实例 [$($running[0].Index)] $($running[0].Name) (Android $($running[0].Ver)) -> $serial"
        } elseif ($running.Count -gt 1) {
            Write-Host "`n检测到多个运行中的模拟器实例，请选择要操作的目标：" -ForegroundColor Yellow
            for ($i = 0; $i -lt $running.Count; $i++) {
                Write-Host "  [$i] $($running[$i].Name) (Android $($running[$i].Ver)) - $($running[$i].Addr)"
            }
            $choice = Read-Host "请输入序号 (0-$($running.Count - 1))"
            if ($choice -match '^\d+$' -and [int]$choice -lt $running.Count) {
                $serial = $running[[int]$choice].Addr
            } else {
                Write-Err "无效选择。"
                exit 1
            }
        }
    }

    if (-not $serial) {
        $devs = (& $adb devices | Select-String '^\S+\s+device$') | ForEach-Object { ($_ -split '\s+')[0] }
        if ($devs.Count -eq 1) {
            $serial = $devs[0]
        } elseif ($devs.Count -gt 1) {
            Write-Err "检测到多个 ADB 设备，请使用 -Device 参数指定（例如 -Device 127.0.0.1:16384）。"
            exit 1
        }
    }
}

if (-not $serial) {
    Write-Err "未检测到正在运行的 MuMu 实例。请先启动模拟器（并开启 Root 权限）后再运行本脚本。"
    exit 1
}

& $adb connect $serial | Out-Null
$state = (& $adb -s $serial get-state 2>$null)
if ($state -ne "device") {
    Write-Err "无法连接到模拟器设备 $serial（当前状态：$state）。"
    exit 1
}
Write-Ok "已连接模拟器: $serial"

# Check Root
$idOut = (& $adb -s $serial shell "su -c id" 2>&1) -join "`n"
if ($idOut -notmatch 'uid=0') {
    Write-Err "当前模拟器未开启 Root 权限。请在 MuMu 模拟器【设置 -> 其他 -> 开启 Root 权限】后重试。"
    exit 1
}
Write-Ok "Root 权限校验通过"

if ($Restore) {
    Write-Info "正在还原 translator.config 备份..."
    $restoreScript = @'
CFG=/data/system/etc/mumu-configs/translator.config
BAK=/data/system/etc/mumu-configs/translator.config.bak
if [ ! -f "$BAK" ]; then
  echo "NO_BACKUP"
  exit 2
fi
mv -f "$BAK" "$CFG"
chown system:system "$CFG"
chmod 644 "$CFG"
am force-stop __PKG__
echo "RESTORED_OK"
'@ -replace '__PKG__', $Package
    $res = (Invoke-AdbSu -Adb $adb -Serial $serial -ScriptText $restoreScript) -join "`n"
    if ($res -match 'NO_BACKUP') {
        Write-Warn "未找到备份文件 /data/system/etc/mumu-configs/translator.config.bak，无需还原。"
        exit 0
    } elseif ($res -match 'RESTORED_OK') {
        Write-Ok "已还原 translator.config 并停止 $Package。"
        exit 0
    } else {
        Write-Err "还原失败：`n$res"
        exit 1
    }
}

# Verify target translator exists on device
$transCheck = (& $adb -s $serial shell "su -c 'test -d /system/etc/mumu-configs/translators/$Translator && echo OK'" 2>&1) -join "`n"
if ($transCheck -notmatch 'OK') {
    Write-Err "模拟器中不存在转译器目录 /system/etc/mumu-configs/translators/$Translator ，当前系统版本可能不适用此脚本。"
    exit 1
}

$escapedPkg = [Regex]::Escape($Package)
$escapedPkgSed = $Package.Replace('.', '\\.')
$ruleLine = "{0,-52}:{1}:H:*:N" -f $escapedPkgSed, $Translator

Write-Info "正在备份配置并写入转译器规则：$ruleLine"

$fixScript = @'
set -e
CFG=/data/system/etc/mumu-configs/translator.config
BAK=/data/system/etc/mumu-configs/translator.config.bak
if [ ! -f "$CFG" ]; then
  echo "MISSING_CFG"
  exit 2
fi
if [ ! -f "$BAK" ]; then
  cp -p "$CFG" "$BAK"
fi
awk -v pat="__PAT__" -v rule="__RULE__" '
BEGIN { inserted=0 }
$0 ~ pat { next }
/^[[:space:]]*#/ || /^[[:space:]]*$/ { print; next }
!inserted { print rule; inserted=1 }
{ print }
END { if (!inserted) print rule }
' "$CFG" > "$CFG.tmp"
mv -f "$CFG.tmp" "$CFG"
chown system:system "$CFG"
chmod 644 "$CFG"

RULE_COUNT=$(grep -c "__PAT__" "$CFG" || true)
echo "RULE_COUNT=$RULE_COUNT"

am force-stop __PKG__
monkey -p __PKG__ -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 4

PIDS=$(pidof __PKG__ || true)
echo "PIDS=$PIDS"
MAIN_PID=""
for p in $PIDS; do
  if grep -q "__PKG__.*/lib/arm64/libcrypto.so" /proc/$p/maps 2>/dev/null; then
    MAIN_PID=$p
    echo "MAIN_PID=$p"
    grep "__PKG__.*/lib/arm64/libcrypto.so" /proc/$p/maps
  fi
done
if [ -z "$MAIN_PID" ]; then
  echo "NO_LIBCRYPTO_MAP"
fi
'@
$fixScript = $fixScript.Replace('__PAT__', $escapedPkgSed).Replace('__RULE__', $ruleLine).Replace('__PKG__', $Package)

$out = Invoke-AdbSu -Adb $adb -Serial $serial -ScriptText $fixScript
$outText = $out -join "`n"

if ($outText -match 'MISSING_CFG') {
    Write-Err "未找到 /data/system/etc/mumu-configs/translator.config。"
    exit 1
}

$ruleCount = 0
if ($outText -match 'RULE_COUNT=(\d+)') { $ruleCount = [int]$matches[1] }

$splitMaps = ($out | Where-Object { $_ -match 'r-xp\s+0006a000|r-xp\s+00085000' })
if ($ruleCount -eq 1 -and ($outText -match 'MAIN_PID=(\d+)') -and -not $splitMaps) {
    $mainPid = $matches[1]
    Write-Ok "修复成功！规则数=$ruleCount，学习通主进程 PID=$mainPid"
    Write-Ok "验证通过：内存中学习通 lib/arm64/libcrypto.so 未出现异常代码段篡改。"
    Write-Host "`n现在可以直接在模拟器中打开学习通，使用手机号 + 验证码登录。" -ForegroundColor Green
    exit 0
} elseif ($outText -match 'NO_LIBCRYPTO_MAP') {
    Write-Warn "已写入规则（规则数=$ruleCount），但暂未检测到进程映射 libcrypto.so（可能应用尚未完全启动）。请手动打开学习通尝试登录。"
    exit 0
} else {
    Write-Err "校验异常，输出如下：`n$outText"
    exit 1
}
