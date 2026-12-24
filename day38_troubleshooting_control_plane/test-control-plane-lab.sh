#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "$0")" && pwd)
test_dir=$(mktemp -d)
trap 'rm -rf -- "$test_dir"' EXIT
mkdir "$test_dir/manifests"

# Redirect the lab's fixed paths and root check only in this temporary test copy.
sed -e "s|^MANIFEST_DIR=.*|MANIFEST_DIR=$test_dir/manifests|" \
    -e "s|^STATE_DIR=.*|STATE_DIR=$test_dir/state|" \
    -e 's/(( EUID == 0 ))/true/' \
    "$script_dir/control-plane-lab.sh" > "$test_dir/lab.sh"
lab=$test_dir/lab.sh
manifests=$test_dir/manifests

cat > "$manifests/kube-apiserver.yaml" <<'EOF'
spec:
  containers:
  - command:
    - kube-apiserver
    - --etcd-servers=https://127.0.0.1:2379
    - --tls-cert-file=/etc/kubernetes/pki/apiserver.crt
EOF
cat > "$manifests/kube-scheduler.yaml" <<'EOF'
spec:
  containers:
  - command:
    - kube-scheduler
    - --kubeconfig=/etc/kubernetes/scheduler.conf
EOF
cat > "$manifests/kube-controller-manager.yaml" <<'EOF'
spec:
  containers:
  - command:
    - kube-controller-manager
    - --kubeconfig=/etc/kubernetes/controller-manager.conf
EOF

for scenario in apiserver-etcd-flag apiserver-cert-path scheduler-kubeconfig controller-kubeconfig; do
  case "$scenario" in
    apiserver-*) manifest=$manifests/kube-apiserver.yaml ;;
    scheduler-*) manifest=$manifests/kube-scheduler.yaml ;;
    controller-*) manifest=$manifests/kube-controller-manager.yaml ;;
  esac
  cp "$manifest" "$test_dir/expected"
  printf 'BREAK\n' | bash "$lab" inject "$scenario"
  if cmp -s "$manifest" "$test_dir/expected"; then
    echo "Injection did not change $scenario" >&2
    exit 1
  fi
  if printf 'BREAK\n' | bash "$lab" inject "$scenario"; then
    echo "A second injection unexpectedly succeeded" >&2
    exit 1
  fi
  bash "$lab" restore
  cmp "$manifest" "$test_dir/expected"
  rm -r -- "$test_dir/state"
done

manifest=$manifests/kube-scheduler.yaml
cp "$manifest" "$test_dir/expected"
if printf 'no\n' | bash "$lab" inject scheduler-kubeconfig; then
  echo "Cancelled injection unexpectedly succeeded" >&2
  exit 1
fi
cmp "$manifest" "$test_dir/expected"
[[ ! -e $test_dir/state ]]

printf 'BREAK\n' | bash "$lab" inject scheduler-kubeconfig
echo '# manual edit' >> "$manifest"
if bash "$lab" restore; then
  echo "Restore unexpectedly overwrote a manual edit" >&2
  exit 1
fi
grep -q 'manual edit' "$manifest"
printf 'RESTORE\n' | bash "$lab" restore --force
cmp "$manifest" "$test_dir/expected"
rm -r -- "$test_dir/state"

echo '    - --kubeconfig=/another/path' >> "$manifest"
if printf 'BREAK\n' | bash "$lab" inject scheduler-kubeconfig; then
  echo "Injection unexpectedly accepted duplicate flags" >&2
  exit 1
fi
[[ ! -e $test_dir/state ]]

mkdir "$test_dir/bin"
cat > "$test_dir/bin/check" <<'EOF'
#!/usr/bin/env bash
if [[ ${DIAG_FAIL:-} == 1 && ${0##*/} == kubectl ]]; then
  exit 42
fi
exit 0
EOF
chmod +x "$test_dir/bin/check"
for command in kubectl systemctl journalctl crictl ls; do
  cp "$test_dir/bin/check" "$test_dir/bin/$command"
done
PATH="$test_dir/bin:$PATH" bash "$script_dir/diagnose-control-plane.sh" > "$test_dir/diagnostics"
if PATH="$test_dir/bin:$PATH" DIAG_FAIL=1 bash "$script_dir/diagnose-control-plane.sh" \
    > "$test_dir/diagnostics" 2>&1; then
  echo "Diagnostics unexpectedly succeeded despite failed checks" >&2
  exit 1
fi
grep -q 'Check failed (exit 42)' "$test_dir/diagnostics"
grep -q '=== Containers, including stopped containers ===' "$test_dir/diagnostics"
echo "All control-plane lab fixture tests passed."
