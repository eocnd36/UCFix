#!/usr/bin/env bash
# 이 Mac의 Command Line Tools에는 오래된 PackageDescription 인터페이스(*.private.swiftinterface)가
# 남아 있어 `swift build`가 매니페스트에서 실패합니다. .tools/toolchain에 그 파일만 뺀 툴체인
# 오버레이를 만들어 그걸로 빌드합니다. CLT를 다시 설치해 고쳐지면 그냥 swift build를 써도 됩니다.
#
#   scripts/swiftpm.sh build -c release
#   scripts/swiftpm.sh test
set -euo pipefail
cd "$(dirname "$0")/.."
CLT=/Library/Developer/CommandLineTools
OV="$PWD/.tools/toolchain"

if [[ ! -x "$OV/usr/bin/swift-package" ]]; then
  echo "▸ 툴체인 오버레이 만드는 중 ($OV)" >&2
  rm -rf "$OV"; mkdir -p "$OV/usr/bin" "$OV/usr/lib/swift/pm"
  for f in "$CLT"/*; do [[ "$(basename "$f")" == usr ]] || ln -s "$f" "$OV/"; done
  for f in "$CLT"/usr/*; do b=$(basename "$f"); [[ $b == bin || $b == lib ]] || ln -s "$f" "$OV/usr/$b"; done
  for f in "$CLT"/usr/bin/*; do ln -s "$f" "$OV/usr/bin/"; done
  for f in "$CLT"/usr/lib/*; do b=$(basename "$f"); [[ $b == swift ]] || ln -s "$f" "$OV/usr/lib/$b"; done
  for f in "$CLT"/usr/lib/swift/*; do b=$(basename "$f"); [[ $b == pm ]] || ln -s "$f" "$OV/usr/lib/swift/$b"; done
  for f in "$CLT"/usr/lib/swift/pm/*; do b=$(basename "$f"); [[ $b == ManifestAPI ]] || ln -s "$f" "$OV/usr/lib/swift/pm/$b"; done
  cp -R "$CLT/usr/lib/swift/pm/ManifestAPI" "$OV/usr/lib/swift/pm/ManifestAPI"
  find "$OV/usr/lib/swift/pm/ManifestAPI" -name "*.private.swiftinterface" -delete
  # swift-package가 오버레이 안에 실제 파일로 있어야 정리된 ManifestAPI를 찾습니다.
  rm "$OV/usr/bin/swift-package"; cp "$CLT/usr/bin/swift-package" "$OV/usr/bin/swift-package"
  for n in swift-build swift-test swift-run; do rm -f "$OV/usr/bin/$n"; ln -s swift-package "$OV/usr/bin/$n"; done
fi

export PATH="$OV/usr/bin:$PATH"
cmd="$1"; shift
if [[ "$cmd" == test ]]; then
  # CLT에는 XCTest가 없어서 Swift Testing 프레임워크 경로를 직접 넘깁니다.
  exec "$OV/usr/bin/swift-test" \
    -Xswiftc -F -Xswiftc "$CLT/Library/Developer/Frameworks" \
    -Xlinker -rpath -Xlinker "$CLT/Library/Developer/Frameworks" \
    -Xlinker -rpath -Xlinker "$CLT/Library/Developer/usr/lib" "$@"
fi
exec "$OV/usr/bin/swift-$cmd" "$@"
