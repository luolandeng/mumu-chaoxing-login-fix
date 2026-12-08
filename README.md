# MuMu 模拟器 12 学习通登录白屏闪退修复

![Platform](https://img.shields.io/badge/Platform-Windows%20%7C%20PowerShell-blue)
![Emulator](https://img.shields.io/badge/MuMu%2012-Android%2012-orange)
![License](https://img.shields.io/badge/License-MIT-green)

**一句话总结**：这不是账号、网络或 Root 检测问题，而是 MuMu 12（Android 12）默认转译器下的一条运行期内存热补丁**按文件名粗匹配 `libcrypto.so`**，误改了学习通自带 OpenSSL 1.1.0 的指令，导致登录后触发 RSA 运算时发生 `SIGSEGV` 闪退。本仓库提供完整技术复盘与一键修复/还原脚本。

---

## 问题表现

在 **MuMu 模拟器 12（Android 12）** 中运行 **学习通（`com.chaoxing.mobile`，`arm64-v8a`）**：

- 输入手机号和短信验证码点击登录后，页面**白屏闪退一下**，随后退回未登录状态。
- 清除应用缓存、重装 APK、切换代理或网络均无法解决。

> **已验证环境**：MuMu 模拟器 12（`6.8.8.0` / Android 12）+ 学习通 `6.3.7`（`arm64-v8a`）。其他在 MuMu 12 Android 12 下自带 `arm64-v8a/libcrypto.so` 并在特定加密调用后闪退的 App 也有可能遇到同一问题。

---

## 快速修复（Windows 一键脚本）

1. 在 MuMu 模拟器设置中**临时开启 Root 权限**，并启动模拟器。
2. 点击页面右上角 `Code` -> `Download ZIP` 下载本项目并解压到本地目录。
3. 双击运行 **`一键修复.bat`**，脚本会自动完成以下操作：
   - 自动定位本机 MuMu 安装目录、`MuMuManager.exe` 与 `adb.exe`；
   - 检测运行中的 Android 12 实例并校验 Root 权限；
   - 备份 `/data/system/etc/mumu-configs/translator.config` 为 `.bak`；
   - 为 `com.chaoxing.mobile` 写入使用内置 `38816` 转译器的规则；
   - 重启学习通并检查进程内存映射，确认 `libcrypto.so` 未再被切片篡改。
4. 修复完成后即可在模拟器中正常登录学习通；之后可按需关闭模拟器 Root 权限。
5. 如需撤销修改，双击运行 **`一键还原.bat`** 即可从 `.bak` 备份恢复。

### 进阶命令行参数（可选）

直接运行 `fix-mumu-chaoxing.ps1` 时支持以下参数，也可用于修复其他受同一问题影响的 App：

| 参数 | 说明 | 默认值 |
| :--- | :--- | :--- |
| `-Restore` | 从 `.bak` 备份恢复 `translator.config` 并停止目标 App | `false` |
| `-Package` | 目标应用包名 | `com.chaoxing.mobile` |
| `-Translator` | 指定使用的 MuMu 内置转译器目录名 | `38816` |
| `-Device` | 多开或自动识别失败时手动指定 ADB 地址（如 `127.0.0.1:16384`） | 自动检测 |
| `-MuMuDir` | 手动指定 MuMu 安装根目录 | 自动检测 |

---

## 手动修复（ADB）

如果本机已配置 `adb` 且模拟器已开启 Root，也可以直接执行这 3 条命令：

```sh
adb shell su -c 'cp -n /data/system/etc/mumu-configs/translator.config /data/system/etc/mumu-configs/translator.config.bak'
adb shell su -c 'sed -i "/com\\.chaoxing\\.mobile/d" /data/system/etc/mumu-configs/translator.config && sed -i "1i com\\.chaoxing\\.mobile                               :38816:H:*:N" /data/system/etc/mumu-configs/translator.config'
adb shell am force-stop com.chaoxing.mobile
```

---

## 技术复盘：为什么会白屏闪退？

### 1. 崩溃链路

1. 提交验证码后，学习通尝试跳转到 `com.chaoxing.mobile/.account.StudyCertificationActivity`。
2. `libsecuritylib.so` 调用学习通自带 OpenSSL 1.1.0（`lib/arm64/libcrypto.so`）执行 RSA 运算：
   ```text
   BN_mod_exp_mont -> BN_mod_mul_montgomery -> bn_mul_fixed_top -> BN_CTX_start
   ```
3. 从 `BN_CTX_start` 返回后，紧接着执行到 `+0x85c70` 处被篡改的指令 `sub sp, sp, #0x60`，导致 ARM64 栈指针 `sp` 凭空偏移 `0x60` 字节。
4. 函数返回时从错位的栈中把堆指针（`[anon:scudo:primary]`）当成返回地址 `lr` 弹出并跳转；堆内存不可执行，被 Houdini 拦截报错：
   ```text
   D houdini : meet illegal address: ... without executable permission.
   F libc    : Fatal signal 11 (SIGSEGV), code -6 (SI_TKILL)
   ```
5. 系统强杀并重启进程，用户看到的就是“白屏闪一下后退回未登录页面”。

### 2. 根因定位：补丁匹配未校验路径

对比存活进程的 `/proc/<pid>/mem` 与磁盘原文件后可以确认：

MuMu 默认转译器下，`libnativebridge.so` 加载的热更库 `libhp12_x86_64.so` 会对系统自带的 BoringSSL 转译桥接库 `/system/lib64/arm64/nb/libcrypto.so` 的 3 个固定偏移做运行时修补（将对应页拆分为独立 `r-xp` 段）。

但由于热补丁逻辑**只按文件名 `libcrypto.so` 匹配，没有校验完整路径**，导致学习通 APK 自带的 `/data/app/.../com.chaoxing.mobile-.../lib/arm64/libcrypto.so` 也被在完全相同的 3 个偏移写入了机器码：

| 偏移 | MuMu 原意修补的系统 `nb/libcrypto.so`（BoringSSL） | 被写入的 ARM64 机器码 | 对学习通 `libcrypto.so`（OpenSSL 1.1.0）的误伤 |
| :--- | :--- | :--- | :--- |
| `+0x6a680` | `CBS_get_asn1` | `d2800000 d65f03c0` (`mov x0, #0; ret`) | 破坏 `X509_PKEY_new` 附近逻辑 |
| `+0x85104` | `EVP_parse_public_key` | `d10183ff` (`sub sp, sp, #0x60`) | 破坏 `BN_mpi2bn` 附近逻辑 |
| **`+0x85c70`** | `d2i_RSA_PUBKEY` | **`d10183ff` (`sub sp, sp, #0x60`)** | **将 `bn_mul_fixed_top` 中的 `54000080` (`b.eq`) 篡改为 `sub sp, sp, #0x60`** |

将 `com.chaoxing.mobile` 切换到 MuMu 内置的 `38816` 转译器后，不会触发该热更补丁，内存中学习通 `libcrypto.so` 与磁盘原文件保持 0 字节差异，登录即可正常通过。

> **给 MuMu 官方的根治建议**：在 `libhp12_x86_64.so` 打 `libcrypto.so` 运行时补丁时校验完整路径前缀（例如限定 `/system/lib64/arm64/nb/libcrypto.so`），即可彻底避免误伤应用私有库。

---

## 常见问题（FAQ）

**Q：模拟器重启后又白屏了怎么办？**  
MuMu 重启时有时会通过云端配置热更覆盖 `/data/system/etc/mumu-configs/translator.config`。如果复发，重新双击运行一次 `一键修复.bat` 即可。

**Q：不想开 Root 有其他绕过办法吗？**  
可以尝试安装 32 位（`armeabi-v7a`）架构的学习通安装包，避开 64 位 `libhp12_x86_64.so` 对 `arm64-v8a/libcrypto.so` 的这组补丁；或者等待 MuMu 官方后续更新修复。

**Q：为什么不打包成 `.exe`，而是发布 `.ps1` + `.bat`？**  
自打包的单文件 `.exe` 容易被杀毒软件误报，且不透明。纯文本 PowerShell + 批处理脚本零依赖、源码一眼可见，也方便大家自行审计或按需修改。
