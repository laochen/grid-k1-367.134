#!/bin/bash
# 用系统 GCC 12 编译 FFmpeg 3.4.13，打开 h264_nvenc 和 h264_cuvid。
# 367.134 只实现 NVENC API 7.0，所以不用 4.0 及更新的 FFmpeg，也不用新的 nv-codec-headers。
# 不要把 CC 指到 /usr/local/gcc-5。不要打开 libnpp 或 cuda-nvcc。
#
# 用法：
#   SDK_INC=/path/to/Video_Codec_SDK_7.0.1/Samples/common/inc bash 04-ffmpeg-3.4.sh
# SDK_INC 里要有 nvEncodeAPI.h、nvcuvid.h、cuviddec.h，且 NVENCAPI_MAJOR_VERSION 为 7。
set -euo pipefail

PREFIX=/usr/local/ffmpeg-nv
FFMPEG_VERSION=3.4.13
SRC="${FFMPEG_SRC:-$HOME/src/ffmpeg-${FFMPEG_VERSION}}"
TARBALL="ffmpeg-${FFMPEG_VERSION}.tar.xz"
URL="https://ffmpeg.org/releases/${TARBALL}"

if [[ -z "${SDK_INC:-}" ]]; then
  for d in \
    "$HOME/Video_Codec_SDK_7.0.1/Samples/common/inc" \
    "$HOME/nvidia/Video_Codec_SDK_7.0.1/Samples/common/inc" \
    /usr/local/Video_Codec_SDK_7.0.1/Samples/common/inc \
    /opt/Video_Codec_SDK_7.0.1/Samples/common/inc
  do
    if [[ -f "$d/nvEncodeAPI.h" ]]; then
      SDK_INC=$d
      break
    fi
  done
fi

if [[ -z "${SDK_INC:-}" || ! -f "$SDK_INC/nvEncodeAPI.h" || ! -f "$SDK_INC/nvcuvid.h" || ! -f "$SDK_INC/cuviddec.h" ]]; then
  echo "用 SDK_INC 指向 Video Codec SDK 7.0.1 的 Samples/common/inc" >&2
  exit 1
fi
major="$(sed -n 's/.*NVENCAPI_MAJOR_VERSION *\([0-9][0-9]*\).*/\1/p' "$SDK_INC/nvEncodeAPI.h" | head -1)"
if [[ "$major" != "7" ]]; then
  echo "nvEncodeAPI.h 的主版本是 ${major:-未知}，这里要用 7.0.1" >&2
  exit 1
fi
if [[ ! -x /usr/local/cuda-8.0/bin/nvcc ]]; then
  echo "先装 CUDA 8.0 工具包：/usr/local/cuda-8.0/bin/nvcc" >&2
  exit 1
fi

sudo dnf install -y gcc gcc-c++ make nasm diffutils pkgconfig wget xz

unset CC CXX CFLAGS CXXFLAGS
mkdir -p "$(dirname "$SRC")"
if [[ ! -f "$SRC/configure" ]]; then
  wget -c -O "/tmp/${TARBALL}" "$URL"
  tar -C "$(dirname "$SRC")" -xf "/tmp/${TARBALL}"
fi

cd "$SRC"
# OpenCloudOS 的 as 拒绝 shrl %ecx。%b1 印成 %cl，cI 允许 %cl 或 0–31 的立即数。
# 源码写的是 (-s)。写成 (-(s)) 会匹配失败，第 125 行继续报错。
sed -i \
  -e 's/sarl %1, %0/sarl %b1, %0/' \
  -e 's/shrl %1, %0/shrl %b1, %0/' \
  -e 's/"ic" ((uint8_t)(-s))/"cI" ((uint8_t)(-s))/' \
  libavcodec/x86/mathops.h
grep -n 'sarl %b1\|shrl %b1\|"cI"' libavcodec/x86/mathops.h

./configure \
  --prefix="$PREFIX" \
  --enable-gpl \
  --enable-nonfree \
  --enable-nvenc \
  --enable-cuda \
  --enable-cuvid \
  --extra-cflags="-fcommon -I/usr/local/cuda-8.0/include -I${SDK_INC}" \
  --extra-ldflags="-L/usr/local/cuda-8.0/lib64"

grep -q '^#define CONFIG_H264_NVENC_ENCODER 1$' config.h
grep -q '^#define CONFIG_H264_CUVID_DECODER 1$' config.h

make -j"$(nproc)"
sudo make install

"$PREFIX/bin/ffmpeg" -hide_banner -version | head -1
"$PREFIX/bin/ffmpeg" -hide_banner -encoders | grep h264_nvenc
"$PREFIX/bin/ffmpeg" -hide_banner -decoders | grep h264_cuvid
echo
echo "运行："
echo "  export PATH=${PREFIX}/bin:\$PATH"
echo '  export LD_LIBRARY_PATH=/usr/local/cuda-8.0/lib64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}'
echo "  ffmpeg -c:v h264_cuvid -gpu 0 -i in.mp4 -c:v h264_nvenc -gpu 0 out.mp4"
