# mido-kernel build harness

为 **Xiaomi Redmi Note 4x (mido / MSM8953 / 骁龙625)** 交叉编译 Linux **3.18.140** 内核，
目的是补齐 [Droidspaces](https://github.com/ravindu644/Droidspaces-OSS) 运行 Linux 容器
所需要、而设备原内核缺失的 namespace / SYSVIPC 配置。

本仓库**不含内核源码**：CI 中按固定提交从公开树拉取，因此体积只有几十 KB，
且构建过程完全可复现、可审计。

## 为什么是这个源码树

设备 `/proc/config.gz` 与 `zeelog/android_kernel_xiaomi_mido @ lineage-17.1` 的
`arch/arm64/configs/mido_defconfig` 做逐项比对：619 个 `=y` 项中 **617 项一致 (99.7%)**，
且 `# CONFIG_PID_NS is not set`、`# CONFIG_UTS_NS is not set`、`CONFIG_MODULE_SIG_FORCE=y`
等特征完全吻合 —— 判定为该设备内核的同一上游。

**已知缺口**：设备内核版本串为 `3.18.140~zLOS/809a23e2`，该提交在公开仓库中不存在
（`~zLOS/` 也不是标准 `setlocalversion` 的输出格式），说明原镜像由构建者的私有分支产生。
因此**无法原样复现**，只能取时间最接近的主线提交（2020-09-13，构建日期 2020-09-19 之前）
并以实机启动结果验证。

## 用法

Actions → `mido-kernel` → Run workflow：

| 输入 | 说明 |
|---|---|
| `mode=baseline` | 用原始 defconfig 编译。作用：验证源码树与工具链匹配，并产出一份「自编译的原版内核」作为对照/兜底。 |
| `mode=patched` | 应用 `config/droidspaces.delta` 后再编译。这是要刷入的候选镜像。 |
| `toolchain=gcc` | 默认。3.18 + GCC 4.9 是该平台最成熟的组合（LineageOS 长期用它构建 mido）。 |
| `toolchain=clang` | 备选。原镜像用的正是 clang 9.0.3 (r353983c)，二者编译器版本见 `BUILDINFO.txt`。 |

产物：`Image.gz-dtb`、`config.baseline`、`config.final`、`BUILDINFO.txt`、`SHA256SUMS.txt`。

## 目录

```
.github/workflows/build.yml   构建流水线
scripts/build.sh              实际构建脚本（可本地复现）
scripts/compare_config.py     配置比对工具（基线 vs 设备实测）
config/droidspaces.delta      配置增量，逐条带理由
reference/running_config.txt  设备上 /proc/config.gz 的实测内容，作为比对基准
```

## 本地复现

在任意 x86_64 Linux（或 WSL2 / 容器）中：

```bash
sudo apt install build-essential bc bison flex libssl-dev libelf-dev python3 curl
MODE=patched TOOLCHAIN=gcc ./scripts/build.sh
```

脚本会自动下载 AOSP 官方工具链（`android-10.0.0_r47` 中的 `aarch64-linux-android-4.9`
与 `clang-r353983c`），无需手动配置交叉编译器。

## 关键判断

- 唯一会改变结构体布局的选项是 **`CONFIG_SYSVIPC`**：`include/linux/sched.h:1519` 会在
  `task_struct` 中插入 `sysv_sem` + `sysv_shm` 两个成员，其后所有字段偏移改变。
  该设备运行时**不加载任何内核模块**（`/proc/modules` 为空，Wi-Fi 等均为内建），
  因此这一布局变化不会破坏任何在用的厂商模块。
- `CONFIG_IPC_NS` / `PID_NS` / `UTS_NS` **不改变** 任何结构体布局
  （`struct nsproxy` 的 `ipc_ns`、`pid_ns_for_children` 在 3.18 是无条件成员）。
- 不关闭 `CONFIG_MODULE_SIG_FORCE`、不关闭 SELinux、不关闭任何安全机制。
- `CONFIG_CGROUP_PIDS` / `CONFIG_CGROUP_NS` 在 3.18 内核中**不存在**（4.3 / 4.6 才引入），
  所以 `--pids-limit` 与 cgroup namespace 属于内核代次限制，非配置问题。
