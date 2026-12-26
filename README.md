# NX595J (Z17s) Droidspaces 内核云端编译

无需本机 Linux：GitHub Actions 的 `ubuntu-22.04` 运行器完成编译，产物 `Image.gz-dtb` 通过 Artifact 下载。
来源：`mxy218/android_kernel_nubia_msm8998` 分支 `lineage-16.0-clang`（Linux 4.4.246，对应魔趣 MK90.0 / Android 9），
已合并 Droidspaces non-GKI 配置与补丁，产物只改内核，不改 ramdisk（保留 Magisk 20.4）。

## 1. 在 GitHub 新建仓库

浏览器打开 https://github.com/new ，仓库名例如 `nx595j-droidspaces-kernel`，
Private 或 Public 均可（Private 账号每月有 2000 分钟免费 Actions 额度，本次约 10–20 分钟）。
**不要勾选** Add a README / .gitignore / license，保持空仓库。

## 2. 推送本目录（Git Bash）

```bash
cd /c/Users/hi/WorkBuddy/2026-12-26-10-04-45/kernel-build/gh-actions-repo
git init -b main
git add .
git -c user.name="hi" -c user.email="hi@example.com" commit -m "Build Droidspaces kernel for NX595J"
git remote add origin https://github.com/<你的GitHub用户名>/nx595j-droidspaces-kernel.git
git push -u origin main
```

推送时按提示在浏览器登录 GitHub 或输入 Personal Access Token（需要 repo 权限）。

## 3. 等待编译

打开仓库的 **Actions** 页面 → 运行 `Build Droidspaces kernel for NX595J` → 约 10–20 分钟。
绿色对勾后进入该次运行，页面底部 **Artifacts** 下载：

```
Image.gz-dtb-nx595j-4.4.246.zip
```

解压后得到 `Image.gz-dtb`、`Image.gz-dtb.sha256`、`kernel.config`，把 `Image.gz-dtb` 放到：

```
C:\Users\hi\WorkBuddy\2026-12-26-10-04-45\export\Image.gz-dtb
```

## 4. 后续（在 Windows 本机完成，无需 WSL）

- 校验：把 `Image.gz-dtb` 推到手机 → 用手机 `/data/adb/magisk/magiskboot` 组装新 boot → 回读比对 kernel/ramdisk → 拉回 `new_boot.img`；
- **此时仍不写 boot**；经你确认后才 `dd` 写入 `/dev/block/bootdevice/by-name/boot` 并重启；
- 回退备份：`backups/boot_mk90_magisk20.4_backup.img`。

## 如果编译失败

Actions 日志中 `Build kernel` 步骤会显示具体报错（例如某个 CONFIG 缺失或补丁冲突），把该段日志贴出来即可调整。
