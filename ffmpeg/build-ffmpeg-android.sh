#!/bin/zsh
# 编译书窝安卓版用的 FFmpeg：和 Tools/build-ffmpeg.sh（iPhone 用的）同一份源码、同一套取舍（LGPL 2.1，不带任何 GPL 组件）。
# 只用来把手机放不了的（DTS、TrueHD、APE、WavPack、WMA、AIFF……）转成 MP4 / M4A，播放本身不经过它。
#
# 用法：zsh Tools/build-ffmpeg-android.sh    输出到 Android/app/src/main/jniLibs/<ABI>/
# 编完把 configure 参数写进 Vendor/FFmpeg/BUILD-android.txt（发布网站时放到网上）。
# 用本机 Android SDK 里的 NDK，不要 CMake。源码没有时从 ffmpeg.org 下载并核对 SHA-256（和 build-ffmpeg.sh 用同一份）。
set -euo pipefail

VERSION=9.1
SHA256=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
API=26

ROOT=${ROOT:-${0:A:h:h}}
SRCROOT=${SRCROOT:-$ROOT/build/ffmpeg}
WORK=${WORK:-$ROOT/build/ffmpeg-android}
OUT=${OUT:-$ROOT/Android/app/src/main/jniLibs}
CORE=${CORE:-$ROOT/Shiye/Convert}
JNI=${JNI:-$ROOT/Android/app/src/main/cpp}
SRC=$SRCROOT/src/ffmpeg-$VERSION
SDK=${ANDROID_HOME:-$HOME/Library/Android/sdk}
NDK=${ANDROID_NDK_HOME:-$(ls -d $SDK/ndk/* | sort -V | tail -1)}
BIN=$NDK/toolchains/llvm/prebuilt/darwin-x86_64/bin
LIBS=(avutil swresample avcodec avformat)
NOTE=${NOTE:-$ROOT/Vendor/FFmpeg/BUILD-android.txt}
JOBS=${JOBS:-$(sysctl -n hw.ncpu)}

# 比 iPhone 多的：aiff、caf（苹果自己会放，安卓不会）；ac3、eac3、alac 的解码（不是每台安卓手机都有）
DEMUXERS=matroska,avi,flv,mpegts,mpegps,mov,ogg,asf,ape,wv,tta,rm,wav,dts,aac,mp3,flac,ac3,eac3,truehd,aiff,caf
MUXERS=mp4
DECODERS=h264,hevc,dca,truehd,mlp,vorbis,opus,wmav1,wmav2,wmapro,cook,ape,wavpack,tta,mp1float,mp2float,mp3float,flac
DECODERS+=,ac3,eac3,alac
DECODERS+=,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_s32be,pcm_f32le,pcm_f32be,pcm_f64le,pcm_f64be,pcm_u8,pcm_s8,pcm_alaw,pcm_mulaw
DECODERS+=,pcm_dvd,pcm_bluray,adpcm_ima_wav,adpcm_ima_qt,adpcm_ms
# 安卓不保证能放 ALAC，无损的编成 FLAC（每台安卓手机都能放）
ENCODERS=aac,flac
PARSERS=h264,hevc,aac,ac3,mpegaudio,dca,mlp,opus,vorbis,flac,cook,mpeg4video,mpegvideo
BSFS=aac_adtstoasc,extract_extradata,mpeg4_unpack_bframes

CONFIGURE_FLAGS=(
  --disable-everything --disable-programs --disable-doc --disable-debug
  --disable-autodetect --disable-network --disable-avdevice --disable-avfilter --disable-swscale
  --enable-zlib --enable-pthreads --enable-pic
  --enable-protocol=file
  --enable-demuxer=$DEMUXERS --enable-muxer=$MUXERS
  --enable-decoder=$DECODERS --enable-encoder=$ENCODERS
  --enable-parser=$PARSERS --enable-bsf=$BSFS
)

if [[ ! -d $SRC ]]; then
  tarball=$SRCROOT/download/ffmpeg-$VERSION.tar.xz
  mkdir -p $SRCROOT/download $SRCROOT/src
  [[ -f $tarball ]] || curl -sSfL --retry 3 -o $tarball https://ffmpeg.org/releases/ffmpeg-$VERSION.tar.xz
  echo "$SHA256  $tarball" | shasum -a 256 -c - >/dev/null || { echo "SHA-256 对不上：$tarball"; exit 1; }
  tar -xJf $tarball -C $SRCROOT/src
fi

# configure 的参数会原样写进编出来的库。编译器只写名字（从 PATH 里找），安装位置写 /，库里就不会带上这台电脑的路径和用户名
export PATH=$BIN:$PATH

build() {
  local abi=$1 arch cpu triple extra=()
  case $abi in
    arm64-v8a)   arch=aarch64; cpu=armv8-a; triple=aarch64-linux-android$API ;;
    armeabi-v7a) arch=arm; cpu=armv7-a; triple=armv7a-linux-androideabi$API; extra=(--enable-neon --enable-thumb) ;;
    # 没装 nasm，x86 的汇编不编（只有模拟器和少数平板、Chromebook 用得到）
    x86_64)      arch=x86_64; cpu=x86-64; triple=x86_64-linux-android$API; extra=(--disable-x86asm) ;;
  esac
  local prefix=$WORK/out/$abi obj=$WORK/obj/$abi dest=$OUT/$abi
  rm -rf $prefix $obj
  mkdir -p $obj $dest
  (
    cd $obj
    $SRC/configure --prefix=/ --target-os=android --arch=$arch --cpu=$cpu --enable-cross-compile \
      --cc=$triple-clang --cxx=$triple-clang++ --ld=$triple-clang \
      --ar=llvm-ar --nm=llvm-nm --ranlib=llvm-ranlib --strip=llvm-strip \
      --host-cc=/usr/bin/clang \
      --disable-static --enable-shared \
      $extra $CONFIGURE_FLAGS > configure.log 2>&1 || { tail -20 configure.log; exit 1; }
    make -j$JOBS > make.log 2>&1 || { tail -40 make.log; exit 1; }
    make install DESTDIR=$prefix > install.log 2>&1
  )
  local lib
  for lib in $LIBS; do
    cp -L $prefix/lib/lib$lib.so $dest/lib$lib.so
    $BIN/llvm-strip --strip-unneeded $dest/lib$lib.so
  done
  # 转换代码和 iPhone 用同一份 C（Shiye/Convert/MediaConvert.c），外面包一层 JNI
  $BIN/$triple-clang -O2 -fPIC -shared -Wall -Wno-deprecated-declarations \
    -DMC_LOSSLESS_ENCODER='"flac"' \
    -I$prefix/include -I$CORE \
    $CORE/MediaConvert.c $JNI/media_convert_jni.c \
    -L$prefix/lib -lavformat -lavcodec -lswresample -lavutil -llog \
    -Wl,-soname,libmediaconvert.so -Wl,--no-undefined \
    -o $dest/libmediaconvert.so
  $BIN/llvm-strip --strip-unneeded $dest/libmediaconvert.so
  if strings $dest/*.so | grep -qF "$HOME"; then
    echo "$abi 的库里带着这台电脑的路径，不能发出去"; exit 1
  fi
}

for abi in ${ABIS:-arm64-v8a armeabi-v7a x86_64}; do
  for one in ${=abi}; do
    build $one
    # Play 要求 64 位的库按 16 KB 对齐
    for f in $OUT/$one/*.so; do
      align=$($BIN/llvm-readelf -lW $f | awk '$1=="LOAD"{print $NF}' | sort -u | tr '\n' ' ')
      print -r -- "$one ${f:t} $(stat -f %z $f) 字节 对齐 $align"
    done
  done
done

cat > $NOTE <<EOF
FFmpeg $VERSION（https://ffmpeg.org/releases/ffmpeg-$VERSION.tar.xz，SHA-256 $SHA256），源码没有改动。
许可：LGPL 2.1 或更高版本（没有用 --enable-gpl、--enable-nonfree）。以独立的动态库（.so）放进安装包的 lib/ 里。
由 Tools/build-ffmpeg-android.sh 用 Android NDK $(basename $NDK) 编译，Android 8.0（API $API）起，arm64-v8a、armeabi-v7a、x86_64 三种。
每种另外加的参数（交叉编译用的编译器、处理器型号）见脚本里的 build。共同的 configure 参数：
${(j: :)CONFIGURE_FLAGS}
EOF
