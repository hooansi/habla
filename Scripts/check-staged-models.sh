#!/bin/sh
# Verify the staged bundled models against the pinned hashes.
# Provenance: FORK.md, section "Bundled models".
# The encoder folder has no single file hash. Check its presence only.
# The zip hash 84bedfe895bd7b5de6e8e89a0803dfc5addf8c0c5bc4c937451716bf7cf7988a
# is the check before unzip.
set -eu
dir="${1:-$HOME/Library/Application Support/Habla-bundled-models}"
fail=0
check() {
  file="$1"; want="$2"
  if [ ! -f "$dir/$file" ]; then
    echo "MISSING: $dir/$file" >&2; fail=1; return
  fi
  got=$(shasum -a 256 "$dir/$file" | awk '{print $1}')
  if [ "$got" != "$want" ]; then
    echo "HASH MISMATCH: $file" >&2
    echo "  want $want" >&2
    echo "  got  $got" >&2
    fail=1; return
  fi
  echo "OK: $file"
}
check "ggml-large-v3-turbo-q5_0.bin" "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
check "Phi-3.5-mini-instruct-Q4_K_M.gguf" "e4165e3a71af97f1b4820da61079826d8752a2088e313af0c7d346796c38eff5"
if [ -d "$dir/ggml-large-v3-turbo-encoder.mlmodelc" ]; then
  echo "OK: ggml-large-v3-turbo-encoder.mlmodelc (folder present)"
else
  echo "MISSING: $dir/ggml-large-v3-turbo-encoder.mlmodelc" >&2; fail=1
fi
exit "$fail"
