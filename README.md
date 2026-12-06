# GRID K1 在 Linux 6.6 上使用驱动 367.134 和 Video Codec SDK 7.0.1

记录在 `gpu01` 上把 NVIDIA 367.134 跑通的过程，方便以后重做。2026-12-03 完成 `nvidia.ko` 和 `nvidia-smi`。2026-12-05 完成 GCC 5.5、`nvidia-uvm` 空壳和 CUDA 8.0 的 `deviceQuery`。

## 结果

四颗 GRID K1 已能被 `nvidia-smi` 识别，驱动版本 `367.134`。CUDA 8.0 的 `deviceQuery` 结果是 `PASS`，驱动和运行时都是 8.0，四卡计算能力 3.0，彼此 peer access 为 Yes。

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
| 编出来的模块 | `kernel/nvidia.ko`，以及 `kernel/nvidia-uvm.ko`（只含空壳） |
| 已安装的 uvm | `/lib/modules/6.6.119-49.22.oc9.x86_64/extra/nvidia-uvm.ko` |
| CUDA 工具包 | `/usr/local/cuda-8.0`。run 文件里附带的 375.26 驱动不要装 |
| 宿主编译器 | GCC 5.5.0，`/usr/local/gcc-5`。不要替换 `/usr/bin/g++` |
| 示例 | `$HOME/NVIDIA_CUDA-8.0_Samples/1_Utilities/deviceQuery` |

367.134 是 GRID K1/K2 的最后一版 Linux 驱动。CUDA 最高 8.0。NVENC 用户态 API 是 7.0（`NvEncodeAPIGetMaxSupportedVersion` 返回 `0x70`）。K1 只有第一代 NVENC，只能做 H.264，不能做 HEVC 编码。

这块驱动不能跑 ONNX GPU。ONNX 只用 CPU 版即可（`onnxruntime` 默认 CPU EP），不需要这块驱动。

## 脚本

在 gpu01 上按这个顺序执行。脚本在 `scripts/`，需要 root 的步骤会自己调用 `sudo`。

| 顺序 | 脚本 | 做什么 |
|---|---|---|
| 1 | `scripts/01-nvidia-modules.sh` | 编译并加载 `nvidia.ko`、`nvidia-uvm.ko`，创建 `/dev/nvidia-uvm` |
| 2 | `scripts/02-cuda-8.0.sh` | 下载 `cuda_8.0.61_375.26_linux-run`，用 `PERL_USE_UNSAFE_INC=1` 只装 Toolkit 和示例 |
| 3 | `scripts/03-gcc-5.5.sh` | 下载 GCC 5.5 和 AUR 的五份 libsanitizer 补丁，装到 `/usr/local/gcc-5`，再编 `deviceQuery` |
| 4 | `scripts/04-ffmpeg-3.4.sh` | 用系统 GCC 12 编译 FFmpeg 3.4.13，打开 `h264_nvenc` 和 `h264_cuvid` |

源码树已经打过 `kernel-6.6.119.patch`。`01` 默认用 `/home/xiaoyong/nvidia驱动/src/NVIDIA-Linux-x86_64-367.134`，可以用 `SRC=` 改。FFmpeg 的 SDK 头文件目录用 `SDK_INC=` 指定。下面各节是这些脚本里每个步骤的原因。

## 补丁

`kernel-6.6.119.patch` 是相对官方 `NVIDIA-Linux-x86_64-367.134.run` 解压结果的完整差异，共 15 个文件，都在 `kernel/` 里。预编译的 `nv-kernel.o_binary` 和用户态 `.so` 没有改，补丁里不含这些二进制。

在解压目录的上一级执行：

```bash
sh NVIDIA-Linux-x86_64-367.134.run --extract-only
cd NVIDIA-Linux-x86_64-367.134
patch -p1 < /path/to/kernel-6.6.119.patch
```

## 只移植了 nvidia.ko

Video Codec SDK 的编解码走 `nvidia.ko`，以及用户态的 `libcuda.so.367.134`、`libnvidia-encode.so.367.134`、`libnvcuvid.so.367.134`。`nvidia-modeset` 和 `nvidia-drm` 没有移植，完整 `make` 会在它们那里失败。`nvidia-uvm` 也不要编完整的 uvm8，只编 NVIDIA 自带的 `uvm_unsupported.c` 空壳。CUDA 8 初始化时会 `modprobe nvidia-uvm`，没有这个空壳时 `cudaGetDeviceCount` 返回 30（`cudaErrorUnknown`）。

| 模块 | 作用 | 这次要不要 |
|---|---|---|
| `nvidia.ko` | 设备节点、CUDA、NVENC/NVDEC | 要 |
| `nvidia-modeset.ko` | 分辨率和显示输出，`/dev/nvidia-modeset` | 无头编码不需要 |
| `nvidia-drm.ko` | DRM/KMS，给 Xorg、Wayland 用 | 不需要 |
| `nvidia-uvm.ko` | 空壳字符设备 `/dev/nvidia-uvm`。`cudaMalloc` 和核函数可用，`cudaMallocManaged` 不可用 | 要，而且只能编空壳 |

`nvidia.ko` 编译时加上 `NV_KERNEL_MODULES=nvidia`。`nvidia-uvm.ko` 单独编，见后面的小节。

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

`SYSSRC` 指到正在运行的内核的 build 目录，里面要有 `.config` 和 `Module.symvers`。OpenCloudOS 上这个目录是 `/usr/src/kernels/$(uname -r)`。`/lib/modules/$(uname -r)/build` 是指向它的符号链接，可以用。不要写成少了版本后缀的 `/lib/modules/6.6.119/build`。版本号必须和 `uname -r` 完全一致，包括 `-49.22.oc9.x86_64`。

不要用 `sudo make`。这份驱动的 Makefile 把 `M=$(PWD)` 传给 kbuild。`sudo` 会清掉 `PWD`，`M` 变成空，kbuild 就会去编内核自己的 `archheaders`，并在头文件目录里执行 `SYNC auto.conf`。后一次还会把 `CONFIG_DEBUG_INFO_BTF_MODULES` 从 `include/generated/autoconf.h` 里拿掉，随后编出的模块无法 `insmod`。内核模块用系统的 `/usr/bin/gcc`（或 `cc`），不要用 `/usr/local/gcc-5`。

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

## GCC 5.5

CUDA 8 的 `nvcc` 用 `-ccbin` 指定的 g++ 来编译宿主代码。`/usr/local/cuda-8.0/include/host_config.h` 在 GNU 主版本大于 5 时直接 `#error`。只删掉这行不够：nvcc 8 解析不了 GCC 12 的 libstdc++ 头文件。

宿主编译器是 GCC 5.5.0，装到 `/usr/local/gcc-5`，链接这台机器自己的 glibc 2.34。不要做旧 glibc 的 sysroot、chroot 或容器，也不要动 `/usr/bin/g++`，内核模块仍然用系统 GCC 12。

配方来自 Arch Linux AUR 的 `gcc5` 5.5.0-3（维护者 severach）。那些补丁只改 `libsanitizer/`，不改编译器本身的 `basename`、`strsignal`、`SIGSTKSZ`。源码和补丁：

- GCC：`https://gcc.gnu.org/pub/gcc/releases/gcc-5.5.0/gcc-5.5.0.tar.xz`
- isl 0.18：`https://libisl.sourceforge.io/isl-0.18.tar.bz2`，解压后软链成源码树里的 `isl`
- 补丁目录：`https://gitea.seeseepuff.be/archlinux/gcc5/raw/branch/master/`

五份补丁都是 `patch -Np1`，都落在 `libsanitizer/`：

- `glibc2.28-ustat.patch`：去掉 `<sys/ustat.h>`，x86_64 上 `SIZEOF_STRUCT_USTAT` 用 32
- `glibc2.30-ipc_perm.patch`：`ipc_perm.mode` 改成 `unsigned int`
- `78_all-libsanitizer-Fix-build-with-glibc-2.42.patch`
- `79_all-sanitizer_common-Remove-reference-to-obsolete-termio.patch`
- `80_all-libsanitizer-Remove-cyclades-and-scc-ioctls.patch`

用系统已经装好的 gmp、mpfr、mpc，不要跑 `./contrib/download_prerequisites`。树内的 gmp 自带一份 `config.h`，编译器包含头文件时会先找到它，把宿主宏 `#undef` 掉。

不要套用 Arch 把 `gcc/config/i386/t-linux64` 里 `lib64` 改成 `lib` 的那条 sed。OpenCloudOS 的库在 `lib64`。

在源码树里关掉 fixincludes，再配置。不要在 configure 命令行上传 `CXX=`。

```bash
cd /tmp/gcc5-aur
tar xf gcc-5.5.0.tar.xz
cd gcc-5.5.0
patch -Np1 < ../glibc2.28-ustat.patch
patch -Np1 < ../glibc2.30-ipc_perm.patch
patch -Np1 < ../78_all-libsanitizer-Fix-build-with-glibc-2.42.patch
patch -Np1 < ../79_all-sanitizer_common-Remove-reference-to-obsolete-termio.patch
patch -Np1 < ../80_all-libsanitizer-Remove-cyclades-and-scc-ioctls.patch
ln -s ../isl-0.18 isl
sed -i 's|\./fixinc\.sh|-c true|' gcc/Makefile.in

mkdir gcc-build && cd gcc-build
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH LIBRARY_PATH CFLAGS CXXFLAGS
../configure \
  --prefix=/usr/local/gcc-5 \
  --disable-libssp \
  --disable-libstdcxx-pch \
  --disable-libunwind-exceptions \
  --disable-multilib \
  --disable-werror \
  --enable-__cxa_atexit \
  --enable-checking=release \
  --enable-clocale=gnu \
  --enable-gnu-indirect-function \
  --enable-gnu-unique-object \
  --enable-languages=c,c++ \
  --enable-linker-build-id \
  --enable-lto \
  --enable-plugin \
  --enable-shared \
  --enable-threads=posix \
  --enable-version-specific-runtime-libs \
  --with-system-zlib \
  --with-isl
sed -e 's/^STAGE1_CXXFLAGS.*$/& -std=gnu++11/' -i Makefile
make -j"$(nproc)" MAKEINFO=true
```

`auto-host.h` 里每个宿主宏都包在 `#ifndef USED_FOR_TARGET` 中。生成的 `gcc/config.h` 若在包含它时这个宏仍有定义，`GATHER_STATISTICS`、`HAVE_STRSIGNAL`、`HAVE_DECL_BASENAME`、`INT64_T_IS_LONG`、`SIZEOF_LONG`、`ENABLE_DECIMAL_FLOAT` 会一起消失。表现是 `hwint.h` 里没有 `HOST_WIDE_INT`，`statistics.h` 报 `GATHER_STATISTICS must be defined`，`system.h` 里 `strsignal` 和 glibc 冲突，`libiberty.h` 里 `basename` 和 glibc 的 C++ 重载冲突，`c-cppbuiltin.c` 里 `ENABLE_DECIMAL_FLOAT` 未声明。

单独预处理 `config.h` 时这些宏可以是对的，真正编译仍会失败。有效的改法是只改生成文件，不要改 `auto-host.h` 本身。libgcc 用的 `tconfig.h` 会先定义 `USED_FOR_TARGET`，再直接包含 `auto-host.h`，那里必须继续跳过宿主宏。

`gcc-build/gcc/config.h` 和 `bconfig.h` 生成之后：

```bash
cd /tmp/gcc5-aur/gcc-5.5.0/gcc-build/gcc
sed -i 's/^#include "auto-host.h"$/#undef USED_FOR_TARGET\n#include "auto-host.h"/' config.h bconfig.h
cd ..
make -j"$(nproc)" MAKEINFO=true
sudo make install
```

改完不要重新 configure，否则这两个生成文件会被覆盖。保持三阶段 bootstrap。CUDA 若把头文件路径写进了 `CPATH`、`C_INCLUDE_PATH`、`CPLUS_INCLUDE_PATH` 或 `LIBRARY_PATH`，上面的 `unset` 不能省。

`--enable-version-specific-runtime-libs` 把 libgcc 装到：

```text
/usr/local/gcc-5/lib/gcc/x86_64-unknown-linux-gnu/5.5.0/
```

这里有 `libgcc.a` 和 `libgcc_eh.a`，没有 `libgcc_s.so`。系统只有 `/lib64/libgcc_s.so.1`（指向 `libgcc_s-12.so.1`），没有 `/usr/lib64/libgcc_s.so`。nvcc 链接 `deviceQuery` 时会报 `找不到 -lgcc_s`。在该私有目录放一段 GNU ld 脚本，文件名就是 `libgcc_s.so`：

```bash
libdir=$(/usr/local/gcc-5/bin/g++ -print-libgcc-file-name | xargs dirname)
sudo tee "$libdir/libgcc_s.so" >/dev/null << 'EOF'
/* GNU ld script */
OUTPUT_FORMAT(elf64-x86-64)
GROUP ( /lib64/libgcc_s.so.1 -lgcc )
EOF
```

装好后 `/usr/local/gcc-5/bin/g++ --version` 应打印 `5.5.0`。这份编译器只给 `nvcc -ccbin` 用。

## nvidia-uvm 空壳

CUDA 8 初始化会执行 `modprobe nvidia-uvm`。6.6 上编完整 UVM 会失败，涉及 `mmap_sem`、`vm_flags`、HMM 和 `file_operations`，这次没有移植。`kernel/nvidia-uvm/nvidia-uvm.Kbuild` 在 `KERNEL_NEW_ENOUGH_FOR_UVM` 为 1 时编整份 uvm8，为 0 时只编 `nvidia-uvm/uvm_unsupported.c`。

把这一行改成 0，并保持下去：

```bash
cd /home/xiaoyong/nvidia驱动/src/NVIDIA-Linux-x86_64-367.134/kernel
sed -i 's/^KERNEL_NEW_ENOUGH_FOR_UVM :=.*/KERNEL_NEW_ENOUGH_FOR_UVM := 0/' \
  nvidia-uvm/nvidia-uvm.Kbuild
grep KERNEL_NEW_ENOUGH_FOR_UVM nvidia-uvm/nvidia-uvm.Kbuild
```

`uvm_unsupported.c` 注册字符设备名 `nvidia-uvm`，次设备号 0。`open` 和 `release` 直接成功。`UVM_INITIALIZE`（`0x30000001`）通过 `rmStatus` 返回 `NV_ERR_NOT_SUPPORTED`。`UVM_DEINITIALIZE`（`0x30000002`）返回 0。它自己不创建 `/dev/nvidia-uvm`。加载成功时内核日志是：

```text
Loaded a UVM driver shell (unsupported mode) major device number ...
```

`uvm_unsupported_initialize` 必须 `return NV_ERR_NOT_SUPPORTED`。改成 `NV_OK` 后 ioctl 本身仍返回 0，CUDA 会认为 UVM 已就绪，接着发出的命令落到函数末尾的 `return -EINVAL`，`cudaGetDeviceCount` 变成 11（`invalid argument`）。返回 `NV_ERR_NOT_SUPPORTED` 时，CUDA 跳过统一内存，继续枚举设备。普通 `cudaMalloc` 和核函数可以跑，`cudaMallocManaged` 不行。

以普通用户编译，显式带上 `PWD`。若之前的 `sudo make` 留下 root 拥有的 `modules.order`，先改回所有者。

```bash
cd /home/xiaoyong/nvidia驱动/src/NVIDIA-Linux-x86_64-367.134/kernel
sudo chown -R "$(id -un):$(id -gn)" .
rm -f nvidia-uvm.ko nvidia-uvm.o nvidia-uvm.mod.o nvidia-uvm.mod.c \
      nvidia-uvm/uvm_unsupported.o nvidia-uvm/.uvm_unsupported.o.cmd .nvidia-uvm*.cmd
unset CC CXX CFLAGS CXXFLAGS CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH LIBRARY_PATH
make PWD="$(pwd)" CC=/usr/bin/gcc HOSTCC=/usr/bin/gcc \
  SYSSRC=/lib/modules/$(uname -r)/build \
  NV_KERNEL_MODULES=nvidia-uvm module
```

kbuild 的输出里应能看到 `M=/home/xiaoyong/nvidia驱动/src/NVIDIA-Linux-x86_64-367.134/kernel`，以及 `CC .../uvm_unsupported.o`。make 可能警告“内核由 `cc` 编译、你在用 `gcc`”。两边都是 Tencent Compiler 12.3.1.8-9，只是程序名不同，可以忽略。

### 加载失败时先看 struct module

`modinfo` 的 vermagic 与 `nvidia.ko` 相同（`6.6.119-49.22.oc9.x86_64 SMP mod_unload modversions`）仍可能 `insmod` 失败：

```text
insmod: ERROR: could not insert module nvidia-uvm.ko: Exec format error
module: x86/modules: Invalid relocation target, existing value is nonzero for type 1
```

类型 1 是 `R_X86_64_64`。文件里的重定位槽已经是 0，把槽清零不会改变结果。内核在套用重定位之前先填写 `struct module` 的依赖链表，再把 `cleanup_module` 的地址写进同一结构。模块若按一份更短的 `struct module` 编译，这个写地址会落在已经被填过的链表头上。

这次的成因是前面那次 `M=` 为空的 `sudo make` 在 `/usr/src/kernels/6.6.119-49.22.oc9.x86_64` 里跑了 `SYNC auto.conf`，生成的 `include/generated/autoconf.h` 丢掉了 `CONFIG_DEBUG_INFO_BTF_MODULES`。正在运行的内核和已经能加载的 `nvidia.ko` 都还有这个选项。它在 `exit` 前面增加 `btf_data_size` 和 `btf_data`，空壳模块因此整体错位。

只把头文件补回去，不要改 `.config`，也不要在内核源码树里再跑 `make`。改 `.config` 会让下一次 kbuild 重新 `syncconfig`，补丁会被覆盖。

```bash
K=$(readlink -f /lib/modules/$(uname -r)/build)
AH="$K/include/generated/autoconf.h"
grep CONFIG_DEBUG_INFO_BTF_MODULES /boot/config-$(uname -r) "$AH"
```

运行中的配置是 `CONFIG_DEBUG_INFO_BTF_MODULES=y`，而 `autoconf.h` 里没有 `#define CONFIG_DEBUG_INFO_BTF_MODULES 1` 时：

```bash
sudo cp -a "$AH" "$AH.bak.$(date +%s)"
echo '#define CONFIG_DEBUG_INFO_BTF_MODULES 1' | sudo tee -a "$AH"
```

然后按上面的用户态 `make` 重编 `nvidia-uvm`。用 `readelf -rW` 核对 `.rela.gnu.linkonce.this_module`：`nvidia.ko` 和 `nvidia-uvm.ko` 里，`init_module` 的偏移都是 `0x148`，`cleanup_module` 都是 `0x4f8`。另外几条偏移为 0 的项是 ksymtab，`nvidia.ko` 里偏移 `0x67`、加数 4 的那条是代码里的相对引用，都不是 `struct module` 的字段。

这台机器的 `python3` 缺少 `encodings`，不能用来改 ELF。也不需要改。

### 安装和设备节点

主设备号由 `alloc_chrdev_region` 动态分配，重新加载后可能变化。按 `/proc/devices` 重建节点。

```bash
cd /home/xiaoyong/nvidia驱动/src/NVIDIA-Linux-x86_64-367.134/kernel
sudo rmmod nvidia_uvm 2>/dev/null || true
sudo insmod ./nvidia-uvm.ko
dmesg | tail -3
sudo rm -f /dev/nvidia-uvm
major=$(awk '/nvidia-uvm/ {print $1}' /proc/devices)
sudo mknod -m 666 /dev/nvidia-uvm c "$major" 0
sudo install -D -m 644 nvidia-uvm.ko /lib/modules/$(uname -r)/extra/nvidia-uvm.ko
sudo depmod -a
```

这次加载后的主设备号是 234。`/proc/devices` 里对应行是 `234 nvidia-uvm`。

## 编译并运行 deviceQuery

只编 `1_Utilities/deviceQuery`，计算能力用 30。`nvcc` 的宿主编译器是刚装的 GCC 5.5。

```bash
cd "$HOME/NVIDIA_CUDA-8.0_Samples/1_Utilities/deviceQuery"
make SMS=30 HOST_COMPILER=/usr/local/gcc-5/bin/g++
export LD_LIBRARY_PATH=/usr/local/cuda-8.0/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
./deviceQuery
```

等价的单行调用是 `nvcc -ccbin /usr/local/gcc-5/bin/g++ -gencode arch=compute_30,code=sm_30`。链接阶段若报 `找不到 -lgcc_s`，先补上面的 `libgcc_s.so` 脚本再编。运行阶段横幅写着 `CUDART static linking`，这是示例自己的字样，不表示没有用到 `/usr/local/cuda-8.0/lib64` 里的 `libcuda.so.367.134`。

2026-12-05 的通过输出：

```text
Detected 4 CUDA Capable device(s)
CUDA Driver Version / Runtime Version          8.0 / 8.0
CUDA Capability Major/Minor version number:    3.0
Total amount of global memory:                 4036 MBytes
Device PCI Domain ID / Bus ID / location ID:   0 / 68 / 0
                                               0 / 69 / 0
                                               0 / 70 / 0
                                               0 / 71 / 0
Peer access between GPU0..GPU3:                Yes
Result = PASS
```

总线号 68–71 就是 `0000:44:00.0` 到 `0000:47:00.0`。四卡之间 peer access 都是 Yes。

以后在这台机器上编译自己的 CUDA 8 程序：

```bash
export PATH=/usr/local/cuda-8.0/bin:$PATH
export LD_LIBRARY_PATH=/usr/local/cuda-8.0/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
nvcc -ccbin /usr/local/gcc-5/bin/g++ -gencode arch=compute_30,code=sm_30 your.cu
```

## FFmpeg 3.4

硬件编解码用系统的 GCC 12 编译 FFmpeg，不要把 `CC` 指到 `/usr/local/gcc-5`。`h264_nvenc` 和 `h264_cuvid` 在运行时加载 `libnvidia-encode.so.367.134`、`libnvcuvid.so.367.134` 和 `libcuda.so.367.134`，这条路径不调用 `nvcc`。

### 版本

用 3.3 或 3.4 系列，脚本固定为最后一版 **3.4.13**。

367.134 的 `NvEncodeAPIGetMaxSupportedVersion` 返回 `0x70`，也就是 NVENC API 7.0。3.3 和 3.4 还能直接对着 Video Codec SDK 7.0.1 的 `nvEncodeAPI.h`、`nvcuvid.h`、`cuviddec.h` 编译。FFmpeg 4.0 起要求的 NVENC API 更高，当前的 `nv-codec-headers` 已经到 12.x。用新头文件能编过，打开编码器时驱动只实现 7.0，会话会失败。用 7.1 或 8.0 的 SDK 头文件也会报驱动 API 不够。

K1 的 NVENC 是第一代，只有 H.264。`hevc_nvenc` 即使出现在 `ffmpeg -encoders` 里，创建会话也会失败。解码用 `h264_cuvid`。

四块卡的 `gpu` 编号就是 `deviceQuery` 的 Device 0 到 3，对应 PCI `0000:44:00.0` 到 `0000:47:00.0`。解码和编码写成同一个数。四路同时跑时，每个进程用 `CUDA_VISIBLE_DEVICES` 只露出一张卡，进程里面的 `gpu` 写 0。

### mathops.h

OpenCloudOS 自带的 GNU as 拒绝 3.4.13 里的移位指令。`libavcodec/x86/mathops.h` 的 `NEG_USR32` 在第 125 行写成 `shrl %1, %0`，约束是 `"ic"`。GCC 12 会把计数放进 `%ecx`，而 `shr` 只接受 `%cl` 或 0–31 的立即数，于是报：

```text
libavcodec/x86/mathops.h:125: 错误：operand type mismatch for `shr'
```

`NEG_SSR32` 的 `sarl` 是同一处写法。改两处指令和约束，`%b1` 把寄存器印成 `%cl`，`cI` 允许 `%cl` 或 0–31 的立即数：

```bash
sed -i \
  -e 's/sarl %1, %0/sarl %b1, %0/' \
  -e 's/shrl %1, %0/shrl %b1, %0/' \
  -e 's/"ic" ((uint8_t)(-s))/"cI" ((uint8_t)(-s))/' \
  libavcodec/x86/mathops.h
```

源码里是 `(-s)`。写成 `(-(s))` 的替换匹配不到，文件不会变，错误还会停在第 125 行。换成 GCC 5.5 也过不了，检查的是系统的 `as`。

GCC 12 默认 `-fno-common`。3.4 里 `ff_log2_tab` 有多处定义，链接时会报多重定义。`configure` 的 `--extra-cflags` 带上 `-fcommon`。

### configure

头文件目录里要有 SDK 7.0.1 的 `nvEncodeAPI.h`（`NVENCAPI_MAJOR_VERSION` 为 7）、`nvcuvid.h` 和 `cuviddec.h`。不要打开 `--enable-libnpp` 或 `--enable-cuda-nvcc`，那两项才会用 `nvcc`，才需要 `-ccbin /usr/local/gcc-5/bin/g++`。

```bash
./configure \
  --prefix=/usr/local/ffmpeg-nv \
  --enable-gpl --enable-nonfree \
  --enable-nvenc --enable-cuda --enable-cuvid \
  --extra-cflags="-fcommon -I/usr/local/cuda-8.0/include -I${SDK_INC}" \
  --extra-ldflags="-L/usr/local/cuda-8.0/lib64"
```

配完后 `config.h` 里要有 `CONFIG_H264_NVENC_ENCODER 1` 和 `CONFIG_H264_CUVID_DECODER 1`。没有的话就是没找到 SDK 7.0.1 的头文件，不要接着 `make`。

装到 `/usr/local/ffmpeg-nv` 后：

```bash
export PATH=/usr/local/ffmpeg-nv/bin:$PATH
export LD_LIBRARY_PATH=/usr/local/cuda-8.0/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
ffmpeg -c:v h264_cuvid -gpu 0 -i in.mp4 -c:v h264_nvenc -gpu 0 out.mp4
```

完整过程在 `scripts/04-ffmpeg-3.4.sh`。`SDK_INC` 指向 SDK 的 `Samples/common/inc`。

### 调用层次和设备号

3.4 的硬件转码走这四层，都在系统 GCC 12 编出来的 `libavformat`、`libavcodec`、`libavutil` 上。库的依赖是 `libavformat` 用 `libavcodec`，`libavcodec` 用 `libavutil`。

1. 容器层 `libavformat` 打开输入，找到视频流。
2. 解码层 `h264_cuvid`。`AVCodecContext.priv_data` 上的 `gpu` 在 `avcodec_open2` 之前设好，解码在对应的 K1 上做完，帧以 `NV12` 回到内存。
3. 编码层 `h264_nvenc`。`gpu` 用同一个编号，预设用 `default`、`fast`、`hp`、`llhq` 这一组，没有后来的 `p1`–`p7`。
4. 容器层把编码包写出去。

`gpu` 就是 CUDA 的设备序号，和 `deviceQuery` 的 Device 一致：

| deviceQuery | PCI | `gpu` |
|---|---|---|
| Device 0 | `0000:44:00.0` | 0 |
| Device 1 | `0000:45:00.0` | 1 |
| Device 2 | `0000:46:00.0` | 2 |
| Device 3 | `0000:47:00.0` | 3 |

命令行是同样的两个 `gpu`：

```bash
ffmpeg -c:v h264_cuvid -gpu 2 -i in.mp4 -c:v h264_nvenc -gpu 2 out.mp4
```

四路一起跑时，每个进程只露出一张卡，进程里面的 `gpu` 写 0。这个 0 是该进程看见的第一张卡，对应 `CUDA_VISIBLE_DEVICES` 里的那块物理 K1：

```bash
CUDA_VISIBLE_DEVICES=0 ffmpeg -c:v h264_cuvid -gpu 0 -i a.mp4 -c:v h264_nvenc -gpu 0 a.out.mp4
CUDA_VISIBLE_DEVICES=1 ffmpeg -c:v h264_cuvid -gpu 0 -i b.mp4 -c:v h264_nvenc -gpu 0 b.out.mp4
CUDA_VISIBLE_DEVICES=2 ffmpeg -c:v h264_cuvid -gpu 0 -i c.mp4 -c:v h264_nvenc -gpu 0 c.out.mp4
CUDA_VISIBLE_DEVICES=3 ffmpeg -c:v h264_cuvid -gpu 0 -i d.mp4 -c:v h264_nvenc -gpu 0 d.out.mp4
```

下面这段按 3.4 的接口写，把一路 H.264 从指定的 K1 解码再编码。`gpu` 取 `argv[1]`，范围 0–3。

```c
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/opt.h>

static void encode_write(AVCodecContext *enc, AVFrame *frame,
                         AVFormatContext *out, AVStream *ost)
{
    AVPacket pkt;
    int ret;

    ret = avcodec_send_frame(enc, frame);
    if (ret < 0)
        return;

    av_init_packet(&pkt);
    while (ret >= 0) {
        ret = avcodec_receive_packet(enc, &pkt);
        if (ret == AVERROR(EAGAIN) || ret == AVERROR_EOF)
            return;
        if (ret < 0)
            return;
        av_packet_rescale_ts(&pkt, enc->time_base, ost->time_base);
        pkt.stream_index = ost->index;
        av_interleaved_write_frame(out, &pkt);
        av_packet_unref(&pkt);
    }
}

int main(int argc, char **argv)
{
    AVFormatContext *in = NULL, *out = NULL;
    AVCodecContext *dec = NULL, *enc = NULL;
    AVCodec *decoder, *encoder;
    AVStream *ost;
    AVPacket pkt;
    AVFrame *frame;
    int v, gpu, ret;

    if (argc != 4)
        return 1;
    gpu = atoi(argv[1]);
    if (gpu < 0 || gpu > 3)
        return 1;

    av_register_all();
    avcodec_register_all();

    if (avformat_open_input(&in, argv[2], NULL, NULL) < 0)
        return 1;
    if (avformat_find_stream_info(in, NULL) < 0)
        return 1;
    v = av_find_best_stream(in, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    if (v < 0)
        return 1;

    decoder = avcodec_find_decoder_by_name("h264_cuvid");
    dec = avcodec_alloc_context3(decoder);
    avcodec_parameters_to_context(dec, in->streams[v]->codecpar);
    dec->pkt_timebase = in->streams[v]->time_base;
    av_opt_set_int(dec->priv_data, "gpu", gpu, 0);
    if (avcodec_open2(dec, decoder, NULL) < 0)
        return 1;

    encoder = avcodec_find_encoder_by_name("h264_nvenc");
    enc = avcodec_alloc_context3(encoder);
    enc->width = dec->width;
    enc->height = dec->height;
    enc->pix_fmt = AV_PIX_FMT_NV12;
    enc->time_base = in->streams[v]->time_base;
    enc->framerate = av_guess_frame_rate(in, in->streams[v], NULL);
    enc->bit_rate = 4000000;
    av_opt_set_int(enc->priv_data, "gpu", gpu, 0);
    av_opt_set(enc->priv_data, "preset", "default", 0);
    if (avcodec_open2(enc, encoder, NULL) < 0)
        return 1;

    avformat_alloc_output_context2(&out, NULL, NULL, argv[3]);
    ost = avformat_new_stream(out, NULL);
    avcodec_parameters_from_context(ost->codecpar, enc);
    ost->time_base = enc->time_base;
    if (!(out->oformat->flags & AVFMT_NOFILE))
        avio_open(&out->pb, argv[3], AVIO_FLAG_WRITE);
    avformat_write_header(out, NULL);

    frame = av_frame_alloc();
    av_init_packet(&pkt);
    while (av_read_frame(in, &pkt) >= 0) {
        if (pkt.stream_index != v) {
            av_packet_unref(&pkt);
            continue;
        }
        ret = avcodec_send_packet(dec, &pkt);
        av_packet_unref(&pkt);
        if (ret < 0)
            break;
        while ((ret = avcodec_receive_frame(dec, frame)) >= 0) {
            frame->pts = frame->best_effort_timestamp;
            encode_write(enc, frame, out, ost);
            av_frame_unref(frame);
        }
    }
    avcodec_send_packet(dec, NULL);
    while (avcodec_receive_frame(dec, frame) >= 0) {
        frame->pts = frame->best_effort_timestamp;
        encode_write(enc, frame, out, ost);
        av_frame_unref(frame);
    }
    encode_write(enc, NULL, out, ost);
    av_write_trailer(out);

    av_frame_free(&frame);
    avcodec_free_context(&dec);
    avcodec_free_context(&enc);
    avformat_close_input(&in);
    if (out && !(out->oformat->flags & AVFMT_NOFILE))
        avio_closep(&out->pb);
    avformat_free_context(out);
    return 0;
}
```

编译和运行。`2` 是第三块 K1，也就是 `0000:46:00.0`：

```bash
export PKG_CONFIG_PATH=/usr/local/ffmpeg-nv/lib/pkgconfig
export LD_LIBRARY_PATH=/usr/local/ffmpeg-nv/lib:/usr/local/cuda-8.0/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
gcc -o transcode transcode.c $(pkg-config --cflags --libs libavformat libavcodec libavutil)
./transcode 2 in.mp4 out.mp4
```
