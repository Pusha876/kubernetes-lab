# Day 35: etcd backup and restore on the GCP lab

This exercise uses the kubeadm cluster from [Day 27](../day27_multi_node_cluster/cka-gcp-lab/README.md): `cka-master` is the single control plane and etcd member, and `cka-worker-1` and `cka-worker-2` run workloads. Three Kubernetes nodes do **not** mean three etcd members. All commands below run on `cka-master` unless stated otherwise.

> **Warning:** Restoring etcd rolls the entire cluster's Kubernetes state back to the snapshot, not just the nginx Deployment. Changes made after the snapshot are lost, including Secrets and other workloads. Persistent volume contents and external systems are not rolled back. Expect an API outage; use a disposable lab, not a production cluster.
>
> **Before rebooting any lab VM:** The repository's [node startup script](../day27_multi_node_cluster/cka-gcp-lab/scripts/node-bootstrap.sh), attached by the [instance template](../day27_multi_node_cluster/cka-gcp-lab/instances.tf), runs on VM boot and can reset kubeadm and remove `/etc/kubernetes`, `/var/lib/etcd`, and user kubeconfigs. If that script is still active, it can wipe the cluster again. Check the actual instance metadata and fix the startup configuration before rebooting; do not assume the script is safe just because the VMs already exist. This could explain the missing `admin.conf` after the earlier restart. An etcd snapshot on the same VM is not a substitute for an off-VM backup.
>
> **Correction to earlier guidance:** A missing `admin.conf` alone does not prove that `kubeadm init` was partial. Do not run `kubeadm reset`, `kubeadm init`, or rejoin workers as a troubleshooting shortcut: first inspect the VM, startup configuration, and available backups.

## 1. Connect and check the cluster

From your workstation, use the Day 27 project and zone (adjust if yours differ):

```bash
gcloud compute ssh cka-master \
  --project cka-kubernetes-lab-508720 --zone us-east1-b
```

On the master, verify your current kubectl context and nodes:

```bash
hostname
kubectl config current-context
kubectl get nodes -o wide
kubectl get pods -n kube-system -o wide
```

Proceed only when all three nodes are `Ready` and the control plane is healthy. If kubectl tries `localhost:8080`, check `echo "$KUBECONFIG"` and `ls -l ~/.kube/config /etc/kubernetes/admin.conf`. If the admin file exists, configure access as described in Day 27; do not overwrite an existing kubeconfig without checking it. If it is missing, stop and investigate rather than rebuilding the cluster.

## 2. Identify etcd, its version, and TLS settings

The kubeadm local etcd is normally a static Pod. Inspect both manifests:

```bash
sudo cat /etc/kubernetes/manifests/etcd.yaml
sudo cat /etc/kubernetes/manifests/kube-apiserver.yaml
sudo crictl ps --name etcd
```

Copy the running **etcd container ID** from the last command and check the actual server version:

```bash
ETCD_CID='<running-etcd-container-id>'
sudo crictl exec "$ETCD_CID" etcd --version
```

Record these values from `etcd.yaml`: `--name`, `--initial-advertise-peer-urls`, `--initial-cluster`, `--listen-client-urls`, `--data-dir`, the `etcd-data` volume's `hostPath` and container `mountPath`, and any `--wal-dir`. The `--cert-file` and `--key-file` are the **server** certificate and key; `--trusted-ca-file` is the CA for client certificates. The API server manifest supplies its etcd endpoint and client credentials via `--etcd-servers`, `--etcd-cafile`, `--etcd-certfile`, and `--etcd-keyfile`.

The following are typical kubeadm values, **not guaranteed**. Use the actual host paths and an endpoint reachable from `cka-master` that matches the server certificate. The API server's client certificate and key authenticate `etcdctl`; do not confuse them with the server certificate:

```bash
ETCD_ENDPOINT='https://127.0.0.1:2379'
ETCD_CA='/etc/kubernetes/pki/etcd/ca.crt'
ETCD_CERT='/etc/kubernetes/pki/apiserver-etcd-client.crt'
ETCD_KEY='/etc/kubernetes/pki/apiserver-etcd-client.key'
```

The manifest paths are container paths: confirm their volume mounts resolve to the same paths on the host. Never expose or copy the private key into the README.

## 3. Install and inspect the tools

Use `etcdctl` and `etcdutl` from the same **major.minor** version as the running server, preferably the exact patch version. Check existing tools:

```bash
command -v etcdctl && etcdctl version
command -v etcdutl && etcdutl version
etcdctl snapshot --help
etcdutl snapshot --help
etcdutl snapshot restore --help
```

If either tool is missing or incompatible, download the matching official Linux release from [etcd releases](https://github.com/etcd-io/etcd/releases), following its installation instructions. For the lab's x86-64 VMs, for example, replace the version with the **actual server version** reported above:

```bash
uname -m                         # continue with this archive only for x86_64
ETCD_VER='v3.5.15'              # example only; change to your server version
WORKDIR=$(mktemp -d)
curl -fL "https://github.com/etcd-io/etcd/releases/download/${ETCD_VER}/etcd-${ETCD_VER}-linux-amd64.tar.gz" \
  -o "$WORKDIR/etcd.tar.gz"
```

Stop if the download failed. Verify the archive against the official release checksum when provided, then extract and install. The install commands replace tools at these paths if they already exist:

```bash
tar -xzf "$WORKDIR/etcd.tar.gz" -C "$WORKDIR"
sudo install -m 0755 "$WORKDIR/etcd-${ETCD_VER}-linux-amd64/etcdctl" /usr/local/bin/etcdctl
sudo install -m 0755 "$WORKDIR/etcd-${ETCD_VER}-linux-amd64/etcdutl" /usr/local/bin/etcdutl
/usr/local/bin/etcdctl version
/usr/local/bin/etcdutl version
```

Re-run the help commands above. If `--bump-revision` and `--mark-compacted` are not both available in `etcdutl snapshot restore --help`, stop and investigate version compatibility before restoring. Do not upgrade the server as part of this exercise.

## 4. Check etcd and create the test Deployment

Use the values set in step 2. Confirm endpoint health and that there is exactly **one** etcd member:

```bash
sudo env ETCDCTL_API=3 /usr/local/bin/etcdctl \
  --endpoints="$ETCD_ENDPOINT" --cacert="$ETCD_CA" \
  --cert="$ETCD_CERT" --key="$ETCD_KEY" endpoint health
sudo env ETCDCTL_API=3 /usr/local/bin/etcdctl \
  --endpoints="$ETCD_ENDPOINT" --cacert="$ETCD_CA" \
  --cert="$ETCD_CERT" --key="$ETCD_KEY" member list -w table
```

If your compatible tools are not in `/usr/local/bin`, substitute their actual absolute paths in these and subsequent commands. Stop if health fails, there is more than one etcd member, or the manifests differ from the single-member layout described here. Multi-member restoration needs a coordinated restore of every member.

Create a uniquely named Deployment in the `default` namespace:

```bash
kubectl -n default create deployment etcd-restore-nginx --image=nginx:1.27 --replicas=2
kubectl -n default rollout status deployment/etcd-restore-nginx --timeout=120s
kubectl -n default get deployment etcd-restore-nginx
kubectl -n default get pods -l app=etcd-restore-nginx -o wide
```

Wait for `2/2` ready before taking the snapshot. If the Deployment already exists, choose another name and use it consistently in the remaining commands.

## 5. Take and verify the snapshot

Do not overwrite an existing snapshot. Stop and preserve it elsewhere first if `/opt/etcd-snapshot.db` already exists:

```bash
sudo ls -l /opt/etcd-snapshot.db
```

If the file does **not** exist, save the live member's snapshot and check its status:

```bash
sudo env ETCDCTL_API=3 /usr/local/bin/etcdctl \
  --endpoints="$ETCD_ENDPOINT" --cacert="$ETCD_CA" \
  --cert="$ETCD_CERT" --key="$ETCD_KEY" \
  snapshot save /opt/etcd-snapshot.db
sudo chmod 600 /opt/etcd-snapshot.db
sudo /usr/local/bin/etcdutl snapshot status /opt/etcd-snapshot.db -w table
```

Proceed only if both commands succeed. Record the revision and copy the snapshot securely to a protected location outside the VM before continuing. Snapshots can contain Secrets and other sensitive cluster data; restrict access and encrypt backups.

## 6. Delete the Deployment

```bash
kubectl -n default delete deployment etcd-restore-nginx
kubectl -n default get deployments
```

Confirm `etcd-restore-nginx` is absent. All other changes made since the snapshot will also be rolled back in the next steps.

## 7. Stop the API server and etcd

The restore creates a new logical etcd cluster. Do not leave an API server writing to the old one while restoring. Check that the restore destination **does not exist**; do not delete or overwrite a previous restore:

```bash
sudo ls -ld /var/lib/etcd-from-backup
```

An `ls` error saying it does not exist is expected. If it exists, stop and investigate. Also stop if the manifest uses a separate `--wal-dir` or a nonstandard layout; this procedure assumes the WAL is inside the data directory.

Move the manifests out of the directory watched by kubelet, API server first:

```bash
sudo mkdir /etc/kubernetes/restore-hold
sudo mv /etc/kubernetes/manifests/kube-apiserver.yaml /etc/kubernetes/restore-hold/
sudo crictl ps --name kube-apiserver
```

Wait until no **running** kube-apiserver container is listed. If the hold directory already exists, stop and inspect it instead of overwriting files. The API will be unavailable from here until step 10.

```bash
sudo mv /etc/kubernetes/manifests/etcd.yaml /etc/kubernetes/restore-hold/
sudo crictl ps --name etcd
```

Wait until no running etcd container is listed. Repeat the checks as needed; kubelet may take time to detect the removed manifests. Do not proceed while either container is still running. Keep backups outside `/etc/kubernetes/manifests`: kubelet reads all non-hidden files there, even backup files.

## 8. Restore into a new data directory

Use the member name and peer URL recorded from the actual etcd manifest. For this single-member lab, `--initial-cluster` must contain exactly that name and peer URL. Replace the examples below:

```bash
ETCD_NAME='cka-master'
ETCD_PEER_URL='https://10.10.0.2:2380'
```

Check these values against `--name`, `--initial-advertise-peer-urls`, and `--initial-cluster` in `/etc/kubernetes/restore-hold/etcd.yaml`. Then restore:

```bash
sudo /usr/local/bin/etcdutl snapshot restore /opt/etcd-snapshot.db \
  --name="$ETCD_NAME" \
  --initial-advertise-peer-urls="$ETCD_PEER_URL" \
  --initial-cluster="${ETCD_NAME}=${ETCD_PEER_URL}" \
  --data-dir=/var/lib/etcd-from-backup \
  --bump-revision=1000000000 --mark-compacted
```

The revision bump and compaction invalidate stale Kubernetes watch caches. The bump must exceed the number of writes since the snapshot; one billion is an example for this short lab, not a universal guarantee. Do not use `--skip-hash-check` for a snapshot created by `etcdctl snapshot save`. If restore fails, leave the original data intact and investigate before continuing.

## 9. Point etcd at the restored data and start it

Edit the held manifest, **not** a copy inside the watched directory. If `/etc/kubernetes/etcd-before-restore.yaml` already exists, preserve it and choose a different backup name before running `cp`:

```bash
sudo cp /etc/kubernetes/restore-hold/etcd.yaml /etc/kubernetes/etcd-before-restore.yaml
sudo nano /etc/kubernetes/restore-hold/etcd.yaml
```

In the `volumes` entry named `etcd-data`, change only `hostPath.path` from its old host directory (typically `/var/lib/etcd`) to `/var/lib/etcd-from-backup`. Keep the container's existing `volumeMounts.mountPath` and etcd's `--data-dir` unchanged: they refer to the **container** path, now backed by the restored host directory. Keep the original data directory untouched.

Save and start the static Pod by moving the edited manifest back:

```bash
sudo mv /etc/kubernetes/restore-hold/etcd.yaml /etc/kubernetes/manifests/etcd.yaml
sudo crictl ps --name etcd
```

Wait for etcd to run, then verify health using the same TLS settings:

```bash
sudo env ETCDCTL_API=3 /usr/local/bin/etcdctl \
  --endpoints="$ETCD_ENDPOINT" --cacert="$ETCD_CA" \
  --cert="$ETCD_CERT" --key="$ETCD_KEY" endpoint health
```

If it fails, inspect `sudo crictl ps -a --name etcd`, `sudo crictl logs <container-id>`, and `sudo journalctl -u kubelet -n 100 --no-pager`. Check the volume mapping, member name, peer URL, and certificate paths. Do not restart the API server until etcd is healthy.

## 10. Restart the API server and verify the restore

```bash
sudo mv /etc/kubernetes/restore-hold/kube-apiserver.yaml /etc/kubernetes/manifests/kube-apiserver.yaml
sudo crictl ps --name kube-apiserver
kubectl get --raw='/readyz?verbose'
kubectl -n default get deploy etcd-restore-nginx
kubectl -n default rollout status deployment/etcd-restore-nginx --timeout=180s
kubectl -n default get pods -l app=etcd-restore-nginx -o wide
kubectl get nodes
```

The API may take a few minutes to return. The Deployment should reappear and eventually show `2/2` ready; the restored pods may be reconciled or recreated rather than retaining their old identities.

Kubernetes also recommends restarting the scheduler, controller manager, and kubelets after an etcd restore to clear stale state. On the master, identify the **running** `kube-scheduler` and `kube-controller-manager` container IDs with `sudo crictl ps`, then stop each with `sudo crictl stop <container-id>`; kubelet recreates these static Pods. Verify they return with `sudo crictl ps`. Restart the kubelet service on each node, one at a time, with `sudo systemctl restart kubelet`, and wait for that node to become `Ready` before proceeding. This is a service restart, **not** a VM reboot. Finally repeat the deployment, pod, node, and API readiness checks above.

## 11. Keep kubeadm configuration consistent

After recovery, update the restored `kubeadm-config` ConfigMap so a future `kubeadm upgrade` does not regenerate the etcd manifest using the old directory:

```bash
kubectl -n kube-system edit configmap kubeadm-config
```

Within `data.ClusterConfiguration`, set the existing `etcd.local.dataDir` to `/var/lib/etcd-from-backup`, preserving the YAML structure and other settings. If absent, add it under `etcd.local`. This field is YAML embedded in a ConfigMap and is not validated by Kubernetes; inspect the saved configuration carefully:

```bash
kubectl -n kube-system get configmap kubeadm-config -o yaml
```

Do not discard the old data directory or snapshot until you have independently validated recovery and decided on a retention plan.

## References

- [etcd disaster recovery](https://etcd.io/docs/v3.5/op-guide/recovery/)
- [Kubernetes: operating etcd clusters](https://kubernetes.io/docs/tasks/administer-cluster/configure-upgrade-etcd/)
- [Kubernetes: reconfiguring a kubeadm cluster](https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/kubeadm-reconfigure/)