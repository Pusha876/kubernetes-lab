#!/usr/bin/env bash
set -u

failures=0

run_check() {
  local label=$1
  shift
  printf '\n=== %s ===\n' "$label"
  if "$@"; then
    return 0
  else
    echo "Check failed (exit $?): $label" >&2
    failures=$((failures + 1))
  fi
}

echo "Read-only diagnostics on this node; failures are reported and remaining checks continue."
echo "Run as root on the control-plane node for kubelet and container runtime access."

run_check "Nodes (API required)" kubectl --request-timeout=5s get nodes -o wide
run_check "System pods (API required)" kubectl --request-timeout=5s get pods -n kube-system -o wide
run_check "Kubelet status" systemctl --no-pager status kubelet
run_check "Recent kubelet logs" journalctl -u kubelet -n 50 --no-pager
run_check "Containers, including stopped containers" crictl ps -a
run_check "Static pod manifests" ls -la /etc/kubernetes/manifests
run_check "Pod log directories" ls /var/log/pods

printf '\nInspect an individual container with: sudo crictl logs <container-id>\n'
printf 'Use sudo crictl inspect <container-id> for more details.\n'
if (( failures > 0 )); then
  echo "$failures check(s) failed." >&2
  exit 1
fi
