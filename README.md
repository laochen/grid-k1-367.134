# GRID K1 在 Linux 6.6 上使用驱动 367.134 和 Video Codec SDK 7.0.1

记录 2026-12-03 在 `gpu01` 上把 NVIDIA 367.134 跑通的过程，方便以后重做。

## 结果

四颗 GRID K1 已能被 `nvidia-smi` 识别，驱动版本 `367.134`。

| 项 | 值 |
|---|---|
| 机器 | `gpu01`，Dell PowerEdge（ACPI DMAR OEM `DELL PE_SC3`） |
| 系统 | OpenCloudOS 9 |
| 内核 | `6.6.119-49.22.oc9.x86_64` |
| 头文件 | `/usr/src/kernels/6.6.119-49.22.oc9.x86_64` |
| GPU | GK107GL GRID K1，PCI ID `10de:0ff2`，子系统 `10de:1012` |
| 设备 | `0000:44:00.0`、`0000:45:00.0`、`0000:46:00.0`、`0000:47:00.0` |
| 单卡显存 | 4036 MiB |
| 驱动包 | `NVIDIA-Linux-x86_64-367.134.run` |
| 源码位置（gpu01） | `/home/xiaoyong/nvidia驱动/src/NVIDIA-Linux-x86_64-367.134` |
| 编出来的模块 | 该目录下 `kernel/nvidia.ko` |

367.134 是 GRID K1/K2 的最后一版 Linux 驱动。CUDA 最高 8.0。NVENC 用户态 API 是 7.0（`NvEncodeAPIGetMaxSupportedVersion` 返回 `0x70`）。K1 只有第一代 NVENC，只能做 H.264，不能做 HEVC 编码。

这块驱动不能跑 ONNX GPU。ONNX 只用 CPU 版即可（`onnxruntime` 默认 CPU EP），不需要这块驱动。

## 补丁

`kernel-6.6.119.patch` 是相对官方 `NVIDIA-Linux-x86_64-367.134.run` 解压结果的完整差异，共 15 个文件，都在 `kernel/` 里。预编译的 `nv-kernel.o_binary` 和用户态 `.so` 没有改，补丁里不含这些二进制。

在解压目录的上一级执行：

```bash
sh NVIDIA-Linux-x86_64-367.134.run --extract-only
cd NVIDIA-Linux-x86_64-367.134
patch -p1 < /path/to/kernel-6.6.119.patch
```

## 只移植了 nvidia.ko

Video Codec SDK 的编解码走 `nvidia.ko`，以及用户态的 `libcuda.so.367.134`、`libnvidia-encode.so.367.134`、`libnvcuvid.so.367.134`。下面三个模块没有移植，完整 `make` 会在它们那里失败：

| 模块 | 作用 | 这次要不要 |
|---|---|---|
| `nvidia.ko` | 设备节点、CUDA、NVENC/NVDEC | 要 |
| `nvidia-modeset.ko` | 分辨率和显示输出，`/dev/nvidia-modeset` | 无头编码不需要 |
| `nvidia-drm.ko` | DRM/KMS，给 Xorg、Wayland 用 | 不需要 |
| `nvidia-uvm.ko` | CUDA 统一虚拟内存，`cudaMallocManaged` | 普通编码不需要 |

编译时必须加上 `NV_KERNEL_MODULES=nvidia`。

## 内核接口改了哪些

改动都在解压后的 `kernel/` 里，用 `LINUX_VERSION_CODE` 包住，旧内核仍走原路径。`MODULE_LICENSE` 保持专有，没有改成 GPL。专有模块不能调用 `EXPORT_SYMBOL_GPL` 的符号，所以没有用 `acpi_fetch_acpi_dev()`。

主要文件：

- `kernel/common/inc/nv-linux.h`
- `kernel/common/inc/nv-mm.h`
- `kernel/common/inc/nv-procfs.h`
- `kernel/common/inc/nv.h`
- `kernel/common/inc/os-interface.h`
- `kernel/nvidia/nv.c`
- `kernel/nvidia/nv-dma.c`
- `kernel/nvidia/nv-mmap.c`
- `kernel/nvidia/nv-procfs.c`
- `kernel/nvidia/nv-acpi.c`
- `kernel/nvidia/nv-vtophys.c`
- `kernel/nvidia/nv-pat.c`
- `kernel/nvidia/os-interface.c`
- `kernel/nvidia/os-mlock.c`
- `kernel/nvidia/nvlink_linux.c`

对应的内核变化：

- 5.0：`do_gettimeofday()` 删除。用 `ktime_get_real_ts64()`，时间结构换成自带的 `nv_timeval`。`access_ok()` 去掉 `VERIFY_READ`。
- 5.6：`ioremap_nocache()` 改为 `ioremap()`。proc 文件从 `file_operations` 换成 `proc_ops`。
- 5.8：`mmap_sem` 改为 `mmap_read_lock()` / `mmap_read_unlock()`。`__vmalloc()` 去掉页保护参数。`__flush_tlb()` 改为 `__flush_tlb_all()`。
- 5.11：不再包含已删除的 `asm/kmap_types.h`。
- 5.13：`follow_pfn()` 删除。在持有 mmap 锁时自己走页表，不用 GPL 的 `follow_pte()`。
- 5.15 起：内核模块编译带 `-nostdinc`，直接包含 `<stdarg.h>` 会失败。改为 `<linux/stdarg.h>`。`on_each_cpu()`、`smp_call_function()` 返回 `void`，调用后自行得到 0。
- 5.17：`PDE_DATA()` 改为 `pde_data()`。
- 5.18：`pci_map_*`、`pci_set_dma_mask()` 改为 `dma_*(&pdev->dev, ...)`。宏参数不能叫 `dev`，否则预处理器会把 `struct pci_dev` 的成员 `->dev` 一并替换掉。
- 5.15 起全局变量 `swiotlb` 删除。探测不到时 `nv_dma_maps_swiotlb()` 保持 false。`swiotlb=force` 不支持。
- 6.0：ACPI 子设备不再走 `acpi_device.children`，改用 `acpi_get_next_object()`。
- 6.2：`acpi_driver.ops.remove` 返回 `void`。
- 6.3：写 `vma->vm_flags` 用 `vm_flags_set()` / `vm_flags_clear()`。
- 6.5：`get_user_pages()` 去掉 `vmas` 参数。6.6 上调用时必须已经持有 mmap 读锁，不能改成 `get_user_pages_unlocked()`。
- `linux/ioctl32.h` 和 `register_ioctl32_conversion()` 在 2.6.36 就没了。6.6 用 `file_operations.compat_ioctl`。
- `struct vm_fault` 从 4.10 起用 `address`，不再有 `virtual_address`。只编 `nvidia` 时，探测宏 `NV_VM_FAULT_HAS_ADDRESS` 不会生成，所以按内核版本判断。不要改用 `real_address`。

`conftest.sh` 没有重写。6.6 上若干探测会失败并落到旧接口，所以上面这些版本判断写在头文件里，盖过错误的探测结果。

## 编译

在 **Linux x86_64** 上编译，Mac 上没有这套内核头文件。

```bash
cd /home/xiaoyong/nvidia驱动/src/NVIDIA-Linux-x86_64-367.134/kernel
make SYSSRC=/usr/src/kernels/6.6.119-49.22.oc9.x86_64 \
     NV_KERNEL_MODULES=nvidia module
```

`SYSSRC` 指到正在运行的内核的 build 目录，里面要有 `.config` 和 `Module.symvers`。OpenCloudOS 上这个目录是 `/usr/src/kernels/$(uname -r)`，不是 `/lib/modules/6.6.119/build`。版本号必须和 `uname -r` 完全一致，包括 `-49.22.oc9.x86_64`。

成功时链接出 `kernel/nvidia.ko`。最后一行 `Skipping BTF generation ... unavailability of vmlinux` 只是没生成 BPF 调试信息，模块可以用。

编译器用的是 `cc`（Tencent Compiler 12.3.1.8-9）。内核当初用的是同系列的 `12.3.1.8-1`。make 会警告编译器小版本不同，这次没有因此失败。

## 安装

用户态库必须是同一份 367.134，不要让安装器重新编译内核模块。

```bash
cd /home/xiaoyong/nvidia驱动/src/NVIDIA-Linux-x86_64-367.134
./nvidia-installer --no-kernel-module

install -D -m 644 kernel/nvidia.ko \
  /lib/modules/$(uname -r)/kernel/drivers/video/nvidia.ko
echo blacklist nouveau > /etc/modprobe.d/blacklist-nouveau.conf
depmod -a
modprobe nvidia
nvidia-smi
```

`/sys/module/nvidia/parameters/NVreg_EnableMSI` 不存在是正常的。这个参数注册时权限是 0，不会出现在 sysfs 里。`modprobe nvidia NVreg_EnableMSI=1` 仍然有效。x86 上这份驱动的 MSI 默认值就是 1（`nv-reg.h` 里 `NV_DEFINE_REG_ENTRY(__NV_ENABLE_MSI, 1)`，文件上方“x86 默认关闭”那句注释是旧的）。

开机自动加载：

```bash
echo nvidia > /etc/modules-load.d/nvidia.conf
```

当前启动参数里已经有 `rd.driver.blacklist=nouveau nouveau.modeset=0`。改完黑名单后执行过 `dracut -f`，initramfs 才会带上。

## 中断失败和启动参数

模块能加载，但一开始 `nvidia-smi` 报：

```text
Unable to determine the device handle for GPU 0000:44:00.0:
The NVIDIA kernel module detected an issue with GPU interrupts.
```

内核日志是：

```text
NVRM: RmInitAdapter failed! (0x12:0x45:1785)
NVRM: rm_init_adapter failed for device bearing minor number 0
```

`0x45` 是 `NV_ERR_IRQ_NOT_FIRING`（请求的中断没有到来）。`0x46` 才是边沿触发，所以 `NVreg_RMEdgeIntrCheck=0` 解决不了。MSI 开或关都是同一个错误。

`/proc/interrupts` 里当时看不到 `nvidia`，因为自检失败后驱动会马上 `free_irq`。失败前传统中断是两两共用的：44 和 46 在 IRQ 39，45 和 47 在 IRQ 41。

原因是这台机器开着 Intel VT-d：

```text
DMAR-IR: Enabled IRQ remapping in xapic mode
iommu: Default domain type: Translated
```

367.134 不会做中断重映射，也不会做 DMA 重映射。BIOS 已经关掉 x2APIC（`x2apic is disabled because BIOS sets x2apic opt out bit`）。

启动参数：

```text
intremap=off iommu=pt
```

写入方式：

```bash
grubby --update-kernel=ALL --args="intremap=off iommu=pt"
grubby --info=DEFAULT | grep args
dracut -f
reboot
```

重启后 `/proc/cmdline` 为：

```text
BOOT_IMAGE=(hd0,msdos1)/vmlinuz-6.6.119-49.22.oc9.x86_64
root=/dev/mapper/centos-root ro crashkernel=auto rhgb quiet
rd.driver.blacklist=nouveau nouveau.modeset=0
intremap=off iommu=pt
```

随后 `modprobe nvidia` 和 `nvidia-smi` 能看到 4 颗 GRID K1，驱动 `367.134`，温度和功耗正常，显存占用 0。

### 这两个参数影响什么

只改变设备 DMA 和中断的投递方式。CPU 核心、频率、NUMA，以及磁盘上的文件系统和数据不会被改。

- `iommu=pt`：本机的 NVMe、RAID、网卡和这几颗 GPU 按物理地址直接 DMA，不再走原来的 Translated 转换。通过 VFIO 分给虚拟机的设备仍然单独隔离。本机设备之间少了 IOMMU 隔离，一块故障设备理论上可以 DMA 到任意物理内存。
- `intremap=off`：关掉中断重映射。这台机器本来就不是 x2APIC。磁盘、网卡、USB 的中断仍走 I/O APIC。少掉的是“设备不能伪造别人的中断”这层隔离。

退回原样：

```bash
grubby --update-kernel=ALL --remove-args="intremap=off iommu=pt"
dracut -f
reboot
```

退回之后这块旧驱动会再次报中断错误。

## 使用 Video Codec SDK 7.0.1

SDK 是另一份包，驱动 run 文件里没有它的头文件。用 7.0.1 的 `nvEncodeAPI.h`、`nvcuvid.h`、`cuviddec.h`。不要用 7.1 或 8.0，那些版本会报驱动 API 不够。

运行时只链接这一套库，不要和更新的 CUDA、更新的 `libnvidia-encode` 混用：

- `/usr/lib64/libcuda.so.367.134`（或安装器放到的 `/usr/lib`）
- `libnvidia-encode.so.367.134`
- `libnvcuvid.so.367.134`

Linux 上开编码会话要走 CUDA，示例一般还要 CUDA 8.0 工具包。K1 上只做 H.264。HEVC 编码会在创建会话时失败。

库的标识字符串是 `NVIDIA NVENCAPI Shared Library 367.134`。功能停在 367 这条分支，不是按文件日期往后续的。
