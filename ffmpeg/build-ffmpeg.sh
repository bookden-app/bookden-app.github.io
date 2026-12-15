#!/bin/zsh
# 编译书窝用的 FFmpeg：只含把 MKV、FLV、TS 这些转成 MP4 要用的部分（LGPL 2.1，不带任何 GPL 组件）。
# 画面原样搬过去不重新编码；只有手机放不了的声音（DTS、TrueHD、Vorbis、WMA……）解出来再编成 AAC 或 ALAC。
#
# 用法：zsh Tools/build-ffmpeg.sh            编真机和模拟器，输出到 Vendor/FFmpeg
#      zsh Tools/build-ffmpeg.sh macosx     只编 Mac 版静态库到 build/ffmpeg/out/macosx（在 Mac 上测转换代码用）
#
# 源码从 ffmpeg.org 下载，核对 SHA-256（和 Homebrew 公布的一致）。不改 FFmpeg 的任何代码。
set -euo pipefail

VERSION=9.1
SHA256=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
MIN_IOS=18.0

ROOT=${0:A:h:h}
WORK=$ROOT/build/ffmpeg
SRC=$WORK/src/ffmpeg-$VERSION
VENDOR=$ROOT/Vendor/FFmpeg
LIBS=(libavutil libswresample libavcodec libavformat)

DEMUXERS=matroska,avi,flv,mpegts,mpegps,mov,ogg,asf,ape,wv,tta,rm,wav,dts,aac,mp3,flac,ac3,eac3,truehd
MUXERS=mp4
# 视频只要 H.264、HEVC 的解码器：转换时不解画面，只靠它们读出 B 帧的排列，才能算对时间戳
DECODERS=h264,hevc,dca,truehd,mlp,vorbis,opus,wmav1,wmav2,wmapro,cook,ape,wavpack,tta,mp1float,mp2float,mp3float,flac
DECODERS+=,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_s32be,pcm_f32le,pcm_f64le,pcm_u8,pcm_alaw,pcm_mulaw
DECODERS+=,pcm_dvd,pcm_bluray,adpcm_ima_wav,adpcm_ms
ENCODERS=aac,aac_at,alac
PARSERS=h264,hevc,aac,ac3,mpegaudio,dca,mlp,opus,vorbis,flac,cook,mpeg4video,mpegvideo
# extract_extradata：TS 这类没有全局参数的，探测时从码流里取出 SPS/PPS；mpeg4_unpack_bframes：老 DivX 的打包 B 帧
BSFS=aac_adtstoasc,extract_extradata,mpeg4_unpack_bframes

CONFIGURE_FLAGS=(
  --disable-everything --disable-programs --disable-doc --disable-debug
  --disable-autodetect --disable-network --disable-avdevice --disable-avfilter --disable-swscale
  --enable-zlib --enable-audiotoolbox --enable-pthreads
  --enable-protocol=file
  --enable-demuxer=$DEMUXERS --enable-muxer=$MUXERS
  --enable-decoder=$DECODERS --enable-encoder=$ENCODERS
  --enable-parser=$PARSERS --enable-bsf=$BSFS
)

fetch() {
  local tarball=$WORK/download/ffmpeg-$VERSION.tar.xz
  if [[ ! -f $tarball ]]; then
    mkdir -p $WORK/download
    curl -sSfL --retry 3 -o $tarball https://ffmpeg.org/releases/ffmpeg-$VERSION.tar.xz
  fi
  echo "$SHA256  $tarball" | shasum -a 256 -c - >/dev/null || { echo "SHA-256 对不上：$tarball"; exit 1; }
  if [[ ! -d $SRC ]]; then
    mkdir -p $WORK/src
    tar -xJf $tarball -C $WORK/src
  fi
}

# $1 = iphoneos / iphonesimulator / macosx
build() {
  local sdk=$1 target shared
  case $sdk in
    iphoneos) target=arm64-apple-ios$MIN_IOS ;;
    iphonesimulator) target=arm64-apple-ios$MIN_IOS-simulator ;;
    macosx) target=arm64-apple-macos14.0 ;;
  esac
  local prefix=$WORK/out/$sdk objdir=$WORK/obj/$sdk
  rm -rf $prefix $objdir
  mkdir -p $objdir
  local extra=()
  if [[ $sdk == macosx ]]; then
    extra=(--enable-static --disable-shared)
  else
    extra=(--disable-static --enable-shared --enable-cross-compile --target-os=darwin --arch=aarch64
           --install-name-dir=@rpath)
  fi
  (
    cd $objdir
    $SRC/configure --prefix=$prefix \
      --cc="$(xcrun -sdk $sdk -f clang)" --sysroot="$(xcrun -sdk $sdk --show-sdk-path)" \
      --extra-cflags="-target $target" --extra-ldflags="-target $target" \
      --host-cflags="-isysroot $(xcrun -sdk macosx --show-sdk-path)" \
      --host-ldflags="-isysroot $(xcrun -sdk macosx --show-sdk-path)" \
      $extra $CONFIGURE_FLAGS > configure.log
    make -j$(sysctl -n hw.ncpu) > make.log 2>&1 || { tail -40 make.log; exit 1; }
    make install > install.log 2>&1
  )
}

# 把 dylib 包成 framework（App Store 只收 framework 形式的动态库），依赖改成 @rpath/xxx.framework/xxx
frameworks() {
  local sdk=$1 platform=$2 prefix=$WORK/out/$1 dest=$WORK/frameworks/$1
  rm -rf $dest
  mkdir -p $dest
  for lib in $LIBS; do
    local dylib=$(ls $prefix/lib/$lib.*.dylib | grep -E "$lib\.[0-9]+\.dylib$")
    local fw=$dest/$lib.framework
    mkdir -p $fw
    cp $dylib $fw/$lib
    install_name_tool -id @rpath/$lib.framework/$lib $fw/$lib 2>/dev/null
    for dep in $LIBS; do
      local old=$(otool -L $fw/$lib | awk '{print $1}' | grep -E "^@rpath/$dep\.[0-9]+\.dylib$" || true)
      [[ -n $old ]] && install_name_tool -change $old @rpath/$dep.framework/$dep $fw/$lib 2>/dev/null
    done
    xcrun strip -x $fw/$lib
    local version=$(grep -E "^Version:" $prefix/lib/pkgconfig/$lib.pc | awk '{print $2}')
    cat > $fw/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>$lib</string>
  <key>CFBundleIdentifier</key><string>org.ffmpeg.$lib</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$lib</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>CFBundleSupportedPlatforms</key><array><string>$platform</string></array>
  <key>MinimumOSVersion</key><string>$MIN_IOS</string>
</dict>
</plist>
EOF
    privacy $fw/$lib > $fw/PrivacyInfo.xcprivacy
    # 链接器给的临时签名标识是 libxxx-哈希，和 Bundle ID 对不上，装机会被拒（MismatchedBundleIDSigningIdentifier）。
    # 按 Bundle ID 重新临时签一次，Xcode 嵌入时再用开发者证书签
    codesign --force --sign - --identifier org.ffmpeg.$lib $fw >/dev/null 2>&1
  done
}

# 隐私清单：苹果要求说明理由的几类接口，用到哪类写哪类。
# 文件时间戳（stat、fstat）：只读 App 自己容器里的文件，C617.1；开机时间（mach_absolute_time）：算耗时，35F9.1
privacy() {
  local symbols=$(nm -u $1) entries=""
  if print -r -- $symbols | grep -qE '^_(f?stat|lstat|fstatat|getattrlist|fgetattrlist|getattrlistbulk|getattrlistat)(\$INODE64)?$'; then
    entries+="<dict><key>NSPrivacyAccessedAPIType</key><string>NSPrivacyAccessedAPICategoryFileTimestamp</string><key>NSPrivacyAccessedAPITypeReasons</key><array><string>C617.1</string></array></dict>"
  fi
  if print -r -- $symbols | grep -qE '^_mach_absolute_time$'; then
    entries+="<dict><key>NSPrivacyAccessedAPIType</key><string>NSPrivacyAccessedAPICategorySystemBootTime</string><key>NSPrivacyAccessedAPITypeReasons</key><array><string>35F9.1</string></array></dict>"
  fi
  print -r -- '<?xml version="1.0" encoding="UTF-8"?>'
  print -r -- '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
  print -r -- "<plist version=\"1.0\"><dict><key>NSPrivacyTracking</key><false/><key>NSPrivacyTrackingDomains</key><array/><key>NSPrivacyCollectedDataTypes</key><array/><key>NSPrivacyAccessedAPITypes</key><array>$entries</array></dict></plist>"
}

fetch
if [[ ${1:-} == macosx ]]; then
  build macosx
  echo "Mac 版静态库：$WORK/out/macosx"
  exit 0
fi

build iphoneos
build iphonesimulator
frameworks iphoneos iPhoneOS
frameworks iphonesimulator iPhoneSimulator

rm -rf $VENDOR
mkdir -p $VENDOR
for lib in $LIBS; do
  xcodebuild -create-xcframework \
    -framework $WORK/frameworks/iphoneos/$lib.framework \
    -framework $WORK/frameworks/iphonesimulator/$lib.framework \
    -output $VENDOR/$lib.xcframework > /dev/null
done
# 头文件真机和模拟器一样，放一份给 C 代码用
cp -R $WORK/out/iphoneos/include $VENDOR/include
cp $SRC/COPYING.LGPLv2.1 $VENDOR/COPYING.LGPLv2.1
cat > $VENDOR/BUILD.txt <<EOF
FFmpeg $VERSION（https://ffmpeg.org/releases/ffmpeg-$VERSION.tar.xz，SHA-256 $SHA256），源码没有改动。
许可：LGPL 2.1 或更高版本（没有用 --enable-gpl、--enable-nonfree）。以动态 framework 形式放进 App。
由 Tools/build-ffmpeg.sh 编译，iOS $MIN_IOS 起，arm64 真机和 arm64 模拟器。configure 参数：
$CONFIGURE_FLAGS
EOF
echo "完成：$VENDOR"
