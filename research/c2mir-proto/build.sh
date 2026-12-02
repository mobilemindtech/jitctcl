#!/bin/sh
# build.sh -- build libc2mirtcl.so (MIR must be built in ./mir first)
set -e
here=$(cd "$(dirname "$0")" && pwd)
lib="$here/../../lib"
gcc -shared -fPIC -O2 -Wall -Wextra -Wno-unused-parameter -o "$here/libc2mirtcl.so" \
    "$here/c2mirtcl.c" \
    -x c -DJT_AOT -DJT_FN= -DJT_DATA= -I"$lib" "$lib/rt_impl.c" -x none \
    -I"$here/mir" "$here/mir/libmir.a" -ldl -lm -lpthread
