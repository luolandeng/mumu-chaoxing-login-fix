# MuMu 12 学习通登录白屏闪退修复

在 MuMu 模拟器 12（Android 12）里跑学习通（`com.chaoxing.mobile`，`arm64-v8a`），输入手机号和验证码点登录后会白屏闪一下，然后退回未登录界面。清缓存、重装、换网络都没用。

排查下来，问题出在 MuMu 默认转译器的运行期内存补丁上：它只按文件名匹配 `libcrypto.so`，没有检查路径，把学习通自带 OpenSSL 1.1.0 里的指令一起改坏了。把学习通切到 MuMu 内置的 `38816` 转译器即可绕开。

验证环境：MuMu 12（`6.8.8.0` / Android 12）+ 学习通 `6.3.7`（`arm64-v8a`）。其他在 MuMu 12 Android 12 下自带 `arm64-v8a/libcrypto.so` 的应用如果出现类似闪退，也可以用同样的方式处理。

## 怎么用

1. 在 MuMu 设置里临时开启 Root 权限，启动模拟器。
2. 点击右上角 `Code` -> `Download ZIP` 下载并解压。
3. 双击 `一键修复.bat`。脚本会自动找本机的 MuMu 目录、`MuMuManager.exe` 和 `adb.exe`，连上当前运行中的实例，备份 `/data/system/etc/mumu-configs/translator.config` 为 `.bak`，写入学习通使用 `38816` 转译器的规则，然后重启学习通并检查内存映射是否正常。
4. 提示通过后直接在模拟器里登录即可，用完可以关掉 Root。
5. 想改回原样的话，双击 `一键还原.bat`。

直接运行 `fix-mumu-chaoxing.ps1` 时还支持这些参数：

| 参数 | 说明 | 默认值 |
| :--- | :--- | :--- |
| `-Restore` | 从 `.bak` 恢复 `translator.config` 并停止目标应用 | `false` |
| `-Package` | 目标包名（可用于其他受影响的应用） | `com.chaoxing.mobile` |
| `-Translator` | 指定的 MuMu 内置转译器目录名 | `38816` |
| `-Device` | 多开或自动识别不到时手动指定 ADB 地址（如 `127.0.0.1:16384`） | 自动检测 |
| `-MuMuDir` | 手动指定 MuMu 安装目录 | 自动检测 |

## 手动改（ADB）

电脑上本来就有 `adb` 且模拟器开了 Root 的话，直接跑这三条命令就行：

```sh
adb shell su -c 'cp -n /data/system/etc/mumu-configs/translator.config /data/system/etc/mumu-configs/translator.config.bak'
adb shell su -c 'sed -i "/com\\.chaoxing\\.mobile/d" /data/system/etc/mumu-configs/translator.config && sed -i "1i com\\.chaoxing\\.mobile                               :38816:H:*:N" /data/system/etc/mumu-configs/translator.config'
adb shell am force-stop com.chaoxing.mobile
```

## 原因

提交验证码后，学习通会拉起 `com.chaoxing.mobile/.account.StudyCertificationActivity`，随后 `libsecuritylib.so` 调用应用自带的 OpenSSL 1.1.0（`lib/arm64/libcrypto.so`）做 RSA 运算：

```text
BN_mod_exp_mont -> BN_mod_mul_montgomery -> bn_mul_fixed_top -> BN_CTX_start
```

在默认转译器下，`libnativebridge.so` 加载的热更库 `libhp12_x86_64.so` 会给系统 BoringSSL 桥接库 `/system/lib64/arm64/nb/libcrypto.so` 的三个固定偏移打内存补丁。因为匹配时没校验完整路径，学习通自己的 `/data/app/.../com.chaoxing.mobile-.../lib/arm64/libcrypto.so` 也在同样的三个偏移被改写了：

| 偏移 | 系统 `nb/libcrypto.so`（BoringSSL）对应函数 | 写入的 ARM64 指令 | 学习通 `libcrypto.so`（OpenSSL 1.1.0）被改坏的位置 |
| :--- | :--- | :--- | :--- |
| `+0x6a680` | `CBS_get_asn1` | `d2800000 d65f03c0` (`mov x0, #0; ret`) | `X509_PKEY_new` 附近 |
| `+0x85104` | `EVP_parse_public_key` | `d10183ff` (`sub sp, sp, #0x60`) | `BN_mpi2bn` 附近 |
| `+0x85c70` | `d2i_RSA_PUBKEY` | `d10183ff` (`sub sp, sp, #0x60`) | `bn_mul_fixed_top` 里的 `54000080` (`b.eq`) 被改成了 `sub sp, sp, #0x60` |

从 `BN_CTX_start` 返回后紧接着就会执行到 `+0x85c70`，多出来的 `sub sp, sp, #0x60` 把 ARM64 栈指针打偏了 `0x60` 字节。函数返回时从错位的栈上把堆指针（`[anon:scudo:primary]`）弹进 `lr` 并跳转过去，堆内存没有执行权限，Houdini 直接报异常并触发 `SIGSEGV`：

```text
D houdini : meet illegal address: ... without executable permission.
F libc    : Fatal signal 11 (SIGSEGV), code -6 (SI_TKILL)
```

系统强杀并重启应用，看起来就是白屏闪一下又退回未登录状态。切到 `38816` 转译器后，这个热补丁不会介入，内存里的 `libcrypto.so` 和磁盘原文件完全一致，登录也就正常了。

## 注意

- MuMu 重启时有时会通过云端热更把 `/data/system/etc/mumu-configs/translator.config` 覆盖回去。如果之后某次重启又复发，再双击跑一遍 `一键修复.bat` 就行。
- 不想开 Root 的话，可以改装 32 位（`armeabi-v7a`）版学习通，避开 64 位的这组补丁。
