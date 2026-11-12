# Manually upgrading a multi-node Kubernetes cluster

This lab covers a kubeadm cluster with one control plane (`cka-master`) and
two workers (`cka-worker-1` and `cka-worker-2`), using Debian/Ubuntu APT
packages. The observed starting cluster and kubeadm version was `1.30.14`.
The commands below describe the next minor-version upgrade to `1.31`; the
upgrade result and selected 1.31 patch version were not recorded here.
Run the commands step by step and stop on any error rather than continuing
with later commands.

Kubernetes does not support skipping minor versions during kubeadm upgrades.
Both 1.30 and 1.31 are end-of-life; for a production cluster, plan to reach a
supported release or migrate to a new cluster. Complete and verify every
node before moving to the next minor version.

## 1. Check the cluster and prepare

On the master, inspect the cluster and its exact node names:

```bash
kubectl get nodes -o wide
kubectl get pods -A
kubeadm version -o short
sudo apt-cache madison kubeadm
sudo kubeadm upgrade plan
```

In the original output, the APT source pointed to `v1.30`, and the upgrade
plan reported `1.30.14` as the latest version in that series. The message
about the remote version being much newer and falling back to `stable-1.30`
does not mean a direct upgrade to that remote version is supported.

Before continuing:

- Back up etcd and any important workload data, and verify that the backups
  can be restored. A single control plane will experience an API interruption.
- Confirm all nodes and system pods are healthy. Check release notes and
  compatibility of the container runtime, CNI, and workloads with 1.31.
  This lab uses Calico; consult the
  [Calico requirements](https://docs.tigera.io/calico/latest/getting-started/kubernetes/requirements)
  and its upgrade instructions before changing its version.
- Ensure enough capacity for drained workloads. Stop and investigate if
  `drain` fails; do not bypass preflight checks or discard local data without
  understanding the consequences.
- Confirm `kubeadm` and `kubelet` are APT-managed on each node. A worker
  needs kubelet, but does not need `kubectl` or a kubeconfig. Run:

  ```bash
  kubeadm version
  kubelet --version
  sudo systemctl status kubelet --no-pager
  dpkg-query -W kubeadm kubelet
  ```

  If either component is missing or installed another way, determine that
  node's installation method before proceeding.

## 2. Change the APT source on the master

Find the existing Kubernetes repository configuration:

```bash
grep -r 'pkgs.k8s.io' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null
```

Edit the matching file, commonly:

```bash
sudo nano /etc/apt/sources.list.d/kubernetes.list
```

Change the repository URL from `v1.30` to `v1.31`, preserving the existing
`signed-by` option and the rest of the line. Do not add a duplicate source.
If the source is missing or `apt update` reports a signing-key error, follow
the [official repository instructions](https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/change-package-repository/)
before continuing.

```bash
sudo apt-get update
apt-cache madison kubeadm kubelet kubectl
```

Choose the same latest available 1.31 patch for all components and record
the exact package version listed by APT. The package version has a suffix
such as `-1.1`; the version passed to kubeadm does not. Replace the placeholders
below with the actual values; they are not installable versions:

```bash
PKG_VERSION='1.31.x-1.1'
K8S_VERSION='v1.31.x'
```

These are shell variables: set them again if opening a new shell or SSH
session. Check that the selected package version is available for each
component and on each node.

## 3. Upgrade the control plane

On `cka-master`, install the target kubeadm first:

```bash
sudo apt-mark unhold kubeadm
sudo apt-get install -y kubeadm="$PKG_VERSION" && sudo apt-mark hold kubeadm
kubeadm version -o short
sudo kubeadm upgrade plan
```

Confirm that the plan identifies the selected 1.31 target and reports no
blocking errors. Then apply it:

```bash
sudo kubeadm upgrade apply "$K8S_VERSION"
```

Check the output for success. Follow the CNI provider's instructions for the
selected compatible version and verify networking before proceeding.

Drain the master before upgrading its kubelet. Use the exact name from
`kubectl get nodes`, not necessarily the short VM name:

```bash
kubectl drain <master-node-name> --ignore-daemonsets
```

Once drain succeeds, on the master:

```bash
sudo apt-mark unhold kubelet kubectl
sudo apt-get install -y kubelet="$PKG_VERSION" kubectl="$PKG_VERSION" && \
  sudo apt-mark hold kubelet kubectl
sudo systemctl daemon-reload
sudo systemctl restart kubelet
sudo systemctl status kubelet --no-pager
```

If installation or restart fails, resolve the error before continuing. After
the kubelet is healthy, uncordon and check the node:

```bash
kubectl uncordon <master-node-name>
kubectl get nodes -o wide
```

## 4. Upgrade the workers one at a time

Complete these steps for `cka-worker-1`, verify it is `Ready`, then repeat
them for `cka-worker-2`. Run `kubectl` commands on the master; run APT,
`kubeadm`, and `systemctl` commands on the worker being upgraded.

1. On the worker, find and edit its own APT source as in step 2, changing
   `v1.30` to `v1.31`. Each node has its own repository configuration.
   Refresh APT and verify the selected package is available:

   ```bash
   sudo apt-get update
   apt-cache madison kubeadm kubelet
   PKG_VERSION='1.31.x-1.1'  # Replace with the selected exact package version.
   ```

2. On the master, drain the worker using its full node name:

   ```bash
   kubectl drain <worker-node-name> --ignore-daemonsets
   ```

   DaemonSet pods are left running; other pods are evicted subject to their
   disruption budgets. If drain fails, investigate before continuing.

3. On the worker, upgrade kubeadm and the local kubelet configuration:

   ```bash
   sudo apt-mark unhold kubeadm
   sudo apt-get install -y kubeadm="$PKG_VERSION" && sudo apt-mark hold kubeadm
   kubeadm version -o short
   sudo kubeadm upgrade node
   ```

4. On the worker, upgrade and restart kubelet:

   ```bash
   sudo apt-mark unhold kubelet
   sudo apt-get install -y kubelet="$PKG_VERSION" && sudo apt-mark hold kubelet
   sudo systemctl daemon-reload
   sudo systemctl restart kubelet
   sudo systemctl status kubelet --no-pager
   ```

   If `kubectl` is also installed on a worker and used against the cluster,
   keep it within the supported version skew; upgrading it to the same patch
   is an option. It is not required for worker operation.

5. On the master, after the worker's kubelet is healthy:

   ```bash
   kubectl uncordon <worker-node-name>
   kubectl get nodes -o wide
   kubectl get pods -A -o wide
   ```

   Wait until the worker is `Ready` and its workloads are healthy before
   starting the next node.

## 5. Verify the upgrade

On the master:

```bash
kubectl get nodes -o wide
kubectl get pods -A -o wide
```

If the NGINX workload from the CoreDNS lab is installed, also check:

```bash
kubectl get daemonset nginx-workers
kubectl get pods -l app=nginx-workers -o wide
```

Confirm all nodes are `Ready` and show the selected kubelet version, system
and application pods are healthy, and, if installed, the NGINX DaemonSet is
ready on its eligible workers. Check the API server version separately:

```bash
kubectl version
```

For further minor upgrades, repeat the complete process with the next minor
repository and a compatible CNI version. See the
[kubeadm upgrade guide](https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/kubeadm-upgrade/)
and [Linux worker upgrade guide](https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/upgrading-linux-nodes/).