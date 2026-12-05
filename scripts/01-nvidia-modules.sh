#!/bin/bash
# 在 gpu01 上编译并加载 nvidia.ko 和 nvidia-uvm 空壳。
# 不要编 nvidia-modeset、nvidia-drm，也不要编完整 uvm8。
# 不要用 sudo make，不要用 /usr/local/gcc-5。
#
# 用法（普通用户，脚本里需要 root 的步骤会自己调用 sudo）：
#   bash 01-nvidia-modules.sh
#
# 源码树要已经打过 kernel-6.6.119.patch。可用 SRC= 改路径。
set -euo pipefail

SRC="${SRC:-/home/xiaoyong/nvidia驱动/src/NVIDIA-Linux-x86_64-367.134}"
KBUILD="/lib/modules/$(uname -r)/build"
AH="$KBUILD/include/generated/autoconf.h"
BOOT_CONFIG="/boot/config-$(uname -r)"
KERNEL_DIR="$SRC/kernel"

if [[ "$(uname -m)" != "x86_64" ]]; then
  echo "要在 gpu01 这种 x86_64 Linux 上执行" >&2
  exit 1
fi
if [[ ! -d "$KERNEL_DIR" || ! -f "$KERNEL_DIR/Makefile" ]]; then
  echo "找不到驱动源码：$KERNEL_DIR" >&2
  exit 1
fi
if [[ ! -e "$KBUILD/Module.symvers" ]]; then
  echo "内核 build 目录不完整：$KBUILD" >&2
  exit 1
fi

if ! grep -q 'intremap=off' /proc/cmdline || ! grep -q 'iommu=pt' /proc/cmdline; then
  echo "当前启动参数里没有 intremap=off iommu=pt。模块可以装上，nvidia-smi 仍会报中断错误。" >&2
fi

# 上次 sudo make 把 M 设空之后，syncconfig 可能从 autoconf.h 拿掉这个宏。
# 运行中的内核有它，模块没有它时，cleanup_module 的重定位会落到已经填过的链表上，insmod 报 Exec format error。
# 只改 autoconf.h。不要改 .config，否则下一次 kbuild 会重新 syncconfig。
restore_btf() {
  if [[ ! -f "$BOOT_CONFIG" || ! -f "$AH" ]]; then
    echo "找不到 $BOOT_CONFIG 或 $AH" >&2
    exit 1
  fi
  if grep -q '^CONFIG_DEBUG_INFO_BTF_MODULES=y$' "$BOOT_CONFIG" \
     && ! grep -q '^#define CONFIG_DEBUG_INFO_BTF_MODULES 1$' "$AH"; then
    echo "补回 CONFIG_DEBUG_INFO_BTF_MODULES"
    sudo cp -a "$AH" "$AH.bak.$(date +%s)"
    echo '#define CONFIG_DEBUG_INFO_BTF_MODULES 1' | sudo tee -a "$AH" >/dev/null
  fi
}

this_module_relocs() {
  readelf -rW "$1" | awk '
    /^Relocation section/ { sec = $0; next }
    sec ~ /\.rela\.gnu\.linkonce\.this_module/ {
      for (i = 1; i <= NF; i++)
        if ($i == "init_module" || $i == "cleanup_module")
          print $1, $i
    }
  '
}

kmake() {
  local modules="$1"
  unset CC CXX CFLAGS CXXFLAGS CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH LIBRARY_PATH
  make PWD="$(pwd)" CC=/usr/bin/gcc HOSTCC=/usr/bin/gcc \
    SYSSRC="$KBUILD" \
    NV_KERNEL_MODULES="$modules" \
    module
}

restore_btf

cd "$KERNEL_DIR"
if find . -user root -print -quit | grep -q .; then
  sudo chown -R "$(id -un):$(id -gn)" .
fi

echo "==== 编译 nvidia.ko ===="
kmake nvidia
[[ -f nvidia.ko ]]

# 用户态库必须是 367.134。安装器不要重新编译内核模块，也不要换成 CUDA run 里的 375.26。
if ! find /usr/lib64 /usr/lib -name 'libcuda.so.367.134' 2>/dev/null | grep -q .; then
  echo "==== 安装 367.134 用户态库 ===="
  cd "$SRC"
  sudo ./nvidia-installer --accept-license --no-questions --silent --no-kernel-module
  cd "$KERNEL_DIR"
fi

echo "==== 安装并加载 nvidia.ko ===="
if lsmod | grep -q '^nvidia_uvm '; then
  sudo rmmod nvidia_uvm
fi
if lsmod | grep -q '^nvidia '; then
  sudo rmmod nvidia
fi
sudo install -D -m 644 nvidia.ko \
  "/lib/modules/$(uname -r)/kernel/drivers/video/nvidia.ko"
echo 'blacklist nouveau' | sudo tee /etc/modprobe.d/blacklist-nouveau.conf >/dev/null
printf '%s\n' nvidia nvidia-uvm | sudo tee /etc/modules-load.d/nvidia.conf >/dev/null
sudo depmod -a
sudo modprobe nvidia
nvidia-smi

echo "==== 编译 nvidia-uvm 空壳 ===="
sed -i 's/^KERNEL_NEW_ENOUGH_FOR_UVM :=.*/KERNEL_NEW_ENOUGH_FOR_UVM := 0/' \
  nvidia-uvm/nvidia-uvm.Kbuild
grep -q '^KERNEL_NEW_ENOUGH_FOR_UVM := 0$' nvidia-uvm/nvidia-uvm.Kbuild
# NV_OK 会让 CUDA 认为 UVM 可用，后续 ioctl 返回 -EINVAL，cudaGetDeviceCount 变成 11。
sed -i 's/return NV_OK;/return NV_ERR_NOT_SUPPORTED;/' nvidia-uvm/uvm_unsupported.c
grep -q 'return NV_ERR_NOT_SUPPORTED;' nvidia-uvm/uvm_unsupported.c

rm -f nvidia-uvm.ko nvidia-uvm.o nvidia-uvm.mod.o nvidia-uvm.mod.c \
  nvidia-uvm/uvm_unsupported.o nvidia-uvm/.uvm_unsupported.o.cmd .nvidia-uvm*.cmd
kmake nvidia-uvm
[[ -f nvidia-uvm.ko ]]

echo "==== 核对 struct module 重定位 ===="
nvidia_relocs="$(this_module_relocs nvidia.ko)"
uvm_relocs="$(this_module_relocs nvidia-uvm.ko)"
echo "nvidia.ko"
echo "$nvidia_relocs"
echo "nvidia-uvm.ko"
echo "$uvm_relocs"
if [[ "$nvidia_relocs" != "$uvm_relocs" ]]; then
  echo "init_module / cleanup_module 偏移不一致，没有加载 nvidia-uvm.ko" >&2
  exit 1
fi
grep -q '0148 init_module' <<<"$uvm_relocs"
grep -q '04f8 cleanup_module' <<<"$uvm_relocs"

echo "==== 加载 nvidia-uvm.ko ===="
sudo rmmod nvidia_uvm 2>/dev/null || true
sudo insmod ./nvidia-uvm.ko
dmesg | tail -3 | grep -F 'Loaded a UVM driver shell'
major="$(awk '/nvidia-uvm/ {print $1}' /proc/devices)"
[[ -n "$major" ]]
sudo rm -f /dev/nvidia-uvm
sudo mknod -m 666 /dev/nvidia-uvm c "$major" 0
sudo install -D -m 644 nvidia-uvm.ko \
  "/lib/modules/$(uname -r)/extra/nvidia-uvm.ko"
sudo depmod -a
# 主设备号是动态的。开机加载模块后再按 /proc/devices 建节点。
sudo tee /usr/local/sbin/nvidia-uvm-mknod >/dev/null << 'EOF'
#!/bin/bash
major=$(awk '/nvidia-uvm/ {print $1}' /proc/devices)
if [[ -z "$major" ]]; then
  echo "nvidia-uvm 还没有出现在 /proc/devices" >&2
  exit 1
fi
rm -f /dev/nvidia-uvm
mknod -m 666 /dev/nvidia-uvm c "$major" 0
EOF
sudo chmod 755 /usr/local/sbin/nvidia-uvm-mknod
sudo tee /etc/systemd/system/nvidia-uvm-dev.service >/dev/null << 'EOF'
[Unit]
Description=Create /dev/nvidia-uvm for the unsupported UVM shell
After=systemd-modules-load.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/nvidia-uvm-mknod

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable nvidia-uvm-dev.service
ls -l /dev/nvidia-uvm
echo "nvidia-uvm 主设备号 $major"
