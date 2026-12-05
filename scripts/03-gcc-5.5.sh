#!/bin/bash
# 安装 GCC 5.5.0 到 /usr/local/gcc-5，给 CUDA 8 的 nvcc -ccbin 用。
# 链接这台机器的 glibc。不要替换 /usr/bin/g++，内核模块仍用系统 GCC 12。
# 不要跑 contrib/download_prerequisites，也不要把 t-linux64 的 lib64 改成 lib。
#
# 用法：
#   bash 03-gcc-5.5.sh
# 已安装且 g++ --version 是 5.5.0 时会跳过编译，只检查 libgcc_s.so。
set -euo pipefail

PREFIX=/usr/local/gcc-5
WORK=/tmp/gcc5-aur
BASE="https://gitea.seeseepuff.be/archlinux/gcc5/raw/branch/master"
PATCHES=(
  glibc2.28-ustat.patch
  glibc2.30-ipc_perm.patch
  78_all-libsanitizer-Fix-build-with-glibc-2.42.patch
  79_all-sanitizer_common-Remove-reference-to-obsolete-termio.patch
  80_all-libsanitizer-Remove-cyclades-and-scc-ioctls.patch
)

write_libgcc_script() {
  local libdir
  libdir="$(dirname "$("$PREFIX/bin/g++" -print-libgcc-file-name)")"
  if [[ ! -f "$libdir/libgcc_s.so" ]]; then
    echo "==== 补 $libdir/libgcc_s.so ===="
    sudo tee "$libdir/libgcc_s.so" >/dev/null << 'EOF'
/* GNU ld script */
OUTPUT_FORMAT(elf64-x86-64)
GROUP ( /lib64/libgcc_s.so.1 -lgcc )
EOF
  fi
}

fix_used_for_target() {
  local f
  for f in "$WORK/gcc-5.5.0/gcc-build/gcc/config.h" \
           "$WORK/gcc-5.5.0/gcc-build/gcc/bconfig.h"; do
    [[ -f "$f" ]] || continue
    grep -q '#undef USED_FOR_TARGET' "$f" && continue
    sed -i 's|#include "auto-host.h"|#undef USED_FOR_TARGET\n#include "auto-host.h"|' "$f"
    echo "已修改 $f"
  done
}

if "$PREFIX/bin/g++" --version 2>/dev/null | grep -q '5\.5\.0'; then
  echo "$PREFIX 里已经是 GCC 5.5.0"
  write_libgcc_script
else
  sudo dnf install -y gcc gcc-c++ make patch wget tar bzip2 xz \
    gmp-devel mpfr-devel libmpc-devel zlib-devel diffutils

  unset CC CXX CFLAGS CXXFLAGS LDFLAGS CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH LIBRARY_PATH
  rm -rf "$WORK"
  mkdir -p "$WORK"
  cd "$WORK"

  wget -c https://gcc.gnu.org/pub/gcc/releases/gcc-5.5.0/gcc-5.5.0.tar.xz
  wget -c https://libisl.sourceforge.io/isl-0.18.tar.bz2
  for p in "${PATCHES[@]}"; do
    wget -c -O "$p" "$BASE/$p"
  done

  tar -xf gcc-5.5.0.tar.xz
  tar -xf isl-0.18.tar.bz2
  ln -s "$WORK/isl-0.18" gcc-5.5.0/isl

  cd gcc-5.5.0
  # 关掉 fixincludes。Arch 那条把 lib64 改成 lib 的 sed 不要用。
  sed -e 's@\./fixinc\.sh@-c true@' -i gcc/Makefile.in
  for p in "${PATCHES[@]}"; do
    patch -Np1 --forward --no-backup-if-mismatch -i "$WORK/$p"
  done

  mkdir gcc-build
  cd gcc-build
  ../configure \
    --prefix="$PREFIX" \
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
  grep '^STAGE1_CXXFLAGS' Makefile | grep -q -- '-std=gnu++11'

  # auto-host.h 的宿主宏包在 #ifndef USED_FOR_TARGET 里。
  # 生成的 config.h / bconfig.h 包含它之前要先 #undef，否则 HOST_WIDE_INT、
  # strsignal、basename 会一起失败。不要改 auto-host.h 本身，也不要重新 configure。
  set +e
  make -j"$(nproc)" MAKEINFO=true
  make_status=$?
  set -e
  if [[ "$make_status" -ne 0 ]]; then
    fix_used_for_target
    make -j"$(nproc)" MAKEINFO=true
  fi

  sudo make install
  "$PREFIX/bin/g++" --version | grep -q '5\.5\.0'
  write_libgcc_script
fi

if [[ -x /usr/local/cuda-8.0/bin/nvcc && -d "$HOME/NVIDIA_CUDA-8.0_Samples/1_Utilities/deviceQuery" ]]; then
  echo "==== 编译 deviceQuery ===="
  cd "$HOME/NVIDIA_CUDA-8.0_Samples/1_Utilities/deviceQuery"
  make SMS=30 HOST_COMPILER="$PREFIX/bin/g++"
  export LD_LIBRARY_PATH="/usr/local/cuda-8.0/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  ./deviceQuery
else
  echo "nvcc 或 deviceQuery 示例还不在，跳过。先跑 02-cuda-8.0.sh 和 01-nvidia-modules.sh。"
fi
