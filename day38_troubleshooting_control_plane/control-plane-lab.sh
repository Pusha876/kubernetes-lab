#!/usr/bin/env bash
set -euo pipefail

MANIFEST_DIR=/etc/kubernetes/manifests
STATE_DIR=/var/lib/day38-control-plane-lab

usage() {
  cat <<'EOF'
Usage:
  sudo bash control-plane-lab.sh inject <scenario>
  sudo bash control-plane-lab.sh restore [--force]
  sudo bash control-plane-lab.sh status

Scenarios:
  apiserver-etcd-flag    Break the API server's etcd flag.
  apiserver-cert-path    Point the API server at a nonexistent certificate.
  scheduler-kubeconfig   Break the scheduler's kubeconfig flag.
  controller-kubeconfig  Break the controller manager's kubeconfig flag.

Use only on a disposable, single-control-plane kubeadm lab.
EOF
}

fail() {
  echo "Error: $*" >&2
  exit 1
}

install_manifest() {
  local source=$1 target=$2 tmp
  tmp=$(mktemp "$MANIFEST_DIR/.day38.XXXXXX")
  if ! cp -p -- "$source" "$tmp"; then
    rm -f -- "$tmp"
    fail "Could not prepare manifest; the backup is in $STATE_DIR."
  fi
  if ! mv -f -- "$tmp" "$target"; then
    rm -f -- "$tmp"
    fail "Could not install manifest; the backup is in $STATE_DIR."
  fi
}

inject() {
  local scenario=$1 manifest flag replacement source count
  case "$scenario" in
    apiserver-etcd-flag)
      manifest=kube-apiserver.yaml
      flag=--etcd-servers=
      replacement=--etcd-server=
      ;;
    apiserver-cert-path)
      manifest=kube-apiserver.yaml
      flag=--tls-cert-file=
      replacement=--tls-cert-file=/day38-nonexistent
      [[ ! -e /day38-nonexistent ]] || fail "/day38-nonexistent already exists."
      ;;
    scheduler-kubeconfig)
      manifest=kube-scheduler.yaml
      flag=--kubeconfig=
      replacement=--day38-invalid-kubeconfig=
      ;;
    controller-kubeconfig)
      manifest=kube-controller-manager.yaml
      flag=--kubeconfig=
      replacement=--day38-invalid-kubeconfig=
      ;;
    *) fail "Unknown scenario: $scenario" ;;
  esac

  source=$MANIFEST_DIR/$manifest
  [[ -f $source && ! -L $source ]] || fail "Expected a regular, non-symlink manifest: $source"
  count=$(grep -F -c -- "$flag" "$source" || true)
  [[ $count == 1 ]] || fail "Expected exactly one line containing $flag in $source; found $count."

  echo "WARNING: This will deliberately break $manifest on this node."
  echo "Use only on a disposable, single-control-plane kubeadm cluster."
  echo "Backups are stored outside the static pod directory in $STATE_DIR."
  read -r -p "Type BREAK to continue: " confirmation
  [[ $confirmation == BREAK ]] || fail "Cancelled; no changes made."

  mkdir -m 700 -- "$STATE_DIR" || fail "Lab state already exists or cannot be created: $STATE_DIR. Inspect it before proceeding."
  cp -p -- "$source" "$STATE_DIR/original.yaml" || fail "Backup failed; inspect $STATE_DIR."
  printf '%s\n' "$manifest" > "$STATE_DIR/manifest-name"
  printf '%s\n' "$scenario" > "$STATE_DIR/scenario"
  sed "s|$flag|$replacement|" "$source" > "$STATE_DIR/injected.yaml"
  cmp -s -- "$source" "$STATE_DIR/injected.yaml" && fail "No change generated; backup retained in $STATE_DIR."
  chmod --reference="$source" "$STATE_DIR/injected.yaml"
  chown --reference="$source" "$STATE_DIR/injected.yaml"
  install_manifest "$STATE_DIR/injected.yaml" "$source"

  echo "Fault injected. Allow the kubelet time to recreate the static pod."
  echo "Recover with: sudo bash control-plane-lab.sh restore"
}

restore() {
  local force=${1:-} manifest target
  [[ -z $force || $force == --force ]] || fail "Unknown restore option: $force"
  [[ -f $STATE_DIR/manifest-name && -f $STATE_DIR/original.yaml ]] ||
    fail "Backup or manifest name missing in $STATE_DIR; inspect it and recover manually."
  manifest=$(<"$STATE_DIR/manifest-name")
  case "$manifest" in
    kube-apiserver.yaml|kube-scheduler.yaml|kube-controller-manager.yaml) ;;
    *) fail "Unexpected manifest name in $STATE_DIR; recover manually." ;;
  esac
  target=$MANIFEST_DIR/$manifest
  [[ ! -L $target ]] || fail "Refusing to overwrite a symlink: $target"
  if [[ -e $target ]] && ! cmp -s -- "$target" "$STATE_DIR/original.yaml"; then
    if [[ ! -f $STATE_DIR/injected.yaml ]] || ! cmp -s -- "$target" "$STATE_DIR/injected.yaml"; then
      [[ $force == --force ]] ||
        fail "Manifest differs from the injected and original versions. Review it first; use restore --force to overwrite your edits."
      echo "WARNING: Overwriting changes made since injection."
      read -r -p "Type RESTORE to continue: " confirmation
      [[ $confirmation == RESTORE ]] || fail "Cancelled; no changes made."
    fi
  fi
  install_manifest "$STATE_DIR/original.yaml" "$target"
  echo "Restored $target. Wait for the kubelet and verify cluster health."
  echo "Backup remains at $STATE_DIR/original.yaml."
  echo "After verifying recovery, remove the state directory to allow another exercise:"
  echo "  sudo rm -r -- $STATE_DIR"
}

status() {
  if [[ ! -d $STATE_DIR ]]; then
    echo "No lab state found."
    return
  fi
  echo "Lab state: $STATE_DIR"
  [[ ! -f $STATE_DIR/scenario ]] || printf 'Scenario: %s\n' "$(<"$STATE_DIR/scenario")"
  [[ ! -f $STATE_DIR/manifest-name ]] || printf 'Manifest: %s\n' "$(<"$STATE_DIR/manifest-name")"
  echo "The state may remain after manual or scripted recovery; verify cluster health."
}

[[ $# -gt 0 ]] || { usage; exit 1; }
case "$1" in
  -h|--help) [[ $# == 1 ]] || fail "Unexpected arguments"; usage; exit 0 ;;
  inject|restore|status) ;;
  *) usage; fail "Unknown command: $1" ;;
esac
(( EUID == 0 )) || fail "Run on the control-plane node as root (for example, with sudo)."
case "$1" in
  inject) [[ $# == 2 ]] || fail "inject requires one scenario"; inject "$2" ;;
  restore) [[ $# -le 2 ]] || fail "restore accepts only --force"; restore "${2:-}" ;;
  status) [[ $# == 1 ]] || fail "status accepts no arguments"; status ;;
esac
