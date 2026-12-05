#!/bin/bash
# 下载 cuda_8.0.61_375.26_linux-run，只安装 Toolkit 和示例。
# 不要执行里面的 NVIDIA-Linux-x86_64-375.26.run，那会换掉 367.134。
#
# Perl 5.26 起不再把当前目录放进 @INC。CUDA 8 的安装脚本写着
# use InstallUtils，在这台系统的 Perl 上会直接退出，Toolkit 装不进去。
# 所以跑内层安装包时要带 PERL_USE_UNSAFE_INC=1。
#
# 用法：
#   bash 02-cuda-8.0.sh
# 下载目录可用 CUDA_DIST= 改。
set -euo pipefail

CUDA_DIST="${CUDA_DIST:-$HOME/cuda-dist}"
URL="https://developer.nvidia.com/compute/cuda/8.0/Prod2/local_installers/cuda_8.0.61_375.26_linux-run"
RUN_NAME="cuda_8.0.61_375.26_linux-run"
MD5_EXPECT="33e1bd980e91af4e55f3ef835c103f9b"
EXTRACT="/tmp/cuda80"

mkdir -p "$CUDA_DIST"
cd "$CUDA_DIST"

if [[ ! -f "$RUN_NAME" ]] || ! echo "$MD5_EXPECT  $RUN_NAME" | md5sum -c -; then
  echo "==== 下载 $RUN_NAME（约 1.4 GB）===="
  wget -c -O "$RUN_NAME.partial" "$URL"
  mv -f "$RUN_NAME.partial" "$RUN_NAME"
  chmod +x "$RUN_NAME"
  echo "$MD5_EXPECT  $RUN_NAME" | md5sum -c -
fi

if [[ ! -x /usr/local/cuda-8.0/bin/nvcc ]]; then
  if [[ -x /usr/local/cuda-8.0/bin/uninstall_cuda_8.0.pl ]]; then
    echo "==== 清掉上次没装完的 /usr/local/cuda-8.0 ===="
    sudo perl /usr/local/cuda-8.0/bin/uninstall_cuda_8.0.pl || true
    sudo rm -rf /usr/local/cuda-8.0 /usr/local/cuda
  fi

  echo "==== 拆开 run 文件 ===="
  rm -rf "$EXTRACT"
  mkdir -p "$EXTRACT"
  sh "$CUDA_DIST/$RUN_NAME" --extract="$EXTRACT"
  toolkit="$(echo "$EXTRACT"/cuda-linux64-rel-8.0.61-*.run)"
  samples="$(echo "$EXTRACT"/cuda-samples-linux-8.0.61-*.run)"
  [[ -f "$toolkit" && -f "$samples" ]]

  if [[ -e "$EXTRACT"/NVIDIA-Linux-x86_64-375.26.run ]]; then
    echo "已跳过 $EXTRACT/NVIDIA-Linux-x86_64-375.26.run"
  fi

  echo "==== 安装 Toolkit 到 /usr/local/cuda-8.0 ===="
  if ! sudo env PERL_USE_UNSAFE_INC=1 sh "$toolkit" -noprompt -prefix=/usr/local/cuda-8.0; then
    echo "非交互安装没有完成。在安装界面接受协议，路径保持 /usr/local/cuda-8.0：" >&2
    echo "  sudo env PERL_USE_UNSAFE_INC=1 sh $toolkit" >&2
    exit 1
  fi
  [[ -x /usr/local/cuda-8.0/bin/nvcc ]]

  echo "==== 安装示例到 $HOME ===="
  if ! env PERL_USE_UNSAFE_INC=1 sh "$samples" -noprompt -prefix="$HOME"; then
    echo "示例要装到当前用户的家目录，不要用 sudo：" >&2
    echo "  env PERL_USE_UNSAFE_INC=1 sh $samples -noprompt -prefix=$HOME" >&2
    exit 1
  fi
fi

/usr/local/cuda-8.0/bin/nvcc --version
echo
echo "把下面两行放进要用 nvcc 的 shell："
echo '  export PATH=/usr/local/cuda-8.0/bin:$PATH'
echo '  export LD_LIBRARY_PATH=/usr/local/cuda-8.0/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}'
