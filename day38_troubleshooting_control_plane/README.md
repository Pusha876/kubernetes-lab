# Day 38: Troubleshooting the control plane

Practice on a **disposable, single-control-plane kubeadm cluster** only. These
exercises deliberately interrupt control-plane components and may make the
entire cluster unavailable. Do not use them on a shared, production, managed
Kubernetes, or multi-control-plane cluster. They assume the local kubelet reads
static pod manifests from `/etc/kubernetes/manifests` and that the node uses
systemd and a CRI runtime. Other layouts are not supported.

Connect directly to the control-plane node using SSH or a console that does not
depend on Kubernetes. Make sure you have `sudo`, Bash, GNU core utilities,
`kubectl`, `crictl` configured for the node's runtime, and a working kubeconfig.
Have an independent cluster/VM backup or a way to rebuild the lab. If you have
multiple kubeconfig files, select the right one before starting.

## Baseline

On the control-plane node, from this directory:

```bash
kubectl get nodes
kubectl get pods -n kube-system -o wide
sudo systemctl status kubelet
sudo crictl ps -a
sudo bash diagnose-control-plane.sh
```

Confirm the control plane is healthy before injecting **one** fault. The
diagnostic script reports individual command failures and continues; it does not
fix anything, and exits nonzero if any check fails. When run via `sudo`, kubectl
may use root's kubeconfig rather than yours; run the kubectl commands as your
normal user if needed.

## Inject a fault

```bash
sudo bash control-plane-lab.sh inject apiserver-etcd-flag
# Or choose one of:
sudo bash control-plane-lab.sh inject apiserver-cert-path
sudo bash control-plane-lab.sh inject scheduler-kubeconfig
sudo bash control-plane-lab.sh inject controller-kubeconfig
```

Type `BREAK` at the confirmation prompt. Do not run all four commands together.
The injector checks that the relevant flag occurs on exactly one manifest line;
it stops without changing the manifest if your kubeadm layout differs. The
original and injected manifests are saved under
`/var/lib/day38-control-plane-lab`, **outside** the directory watched by the
kubelet. Only one exercise can be active at a time. Never place backup files in
`/etc/kubernetes/manifests`: the kubelet can interpret them as additional pods.

Allow a minute for the kubelet to notice the change. Symptoms vary by version
and timing; a stale mirror pod or leader-election lease can delay what you see.

| Scenario | Expected practice symptom | Investigate |
| --- | --- | --- |
| `apiserver-etcd-flag` | API server fails to start; `kubectl` may report connection refused. | Kubelet and API server container logs; API server command flags. |
| `apiserver-cert-path` | API server cannot load its serving certificate. | Container logs, certificate path, and manifest mounts. |
| `scheduler-kubeconfig` | New pods remain unscheduled. | Scheduler container logs and command flags; pod `spec.nodeName` and events. |
| `controller-kubeconfig` | New deployments may have no ReplicaSets or pods. | Controller manager logs and command flags; deployment and ReplicaSet status. |

For the scheduler and controller exercises, create a small deployment **after**
the component has stopped. Choose an isolated namespace and ensure the name
`day38-practice` is not already in use before creating it. For example:

```bash
kubectl create deployment day38-practice --image=nginx
kubectl get deployment,replicaset,pods -l app=day38-practice -o wide
kubectl describe deployment day38-practice
```

For scheduler practice, wait until the controller creates a pod and inspect
`kubectl describe pod <pod-name>` and its `Node` field. An unscheduled pod can
have events; absence of events is not a reliable diagnostic. Image pulls and
other cluster issues can also prevent a pod from becoming ready.

## Investigate and repair

When the API works, inspect the control-plane mirror pods with `kubectl get`,
`describe`, and `logs -n kube-system`. When the API is unavailable, work
directly on the control-plane node:

```bash
sudo systemctl status kubelet
sudo journalctl -u kubelet -n 50 --no-pager
sudo crictl ps -a
sudo crictl logs <container-id>
sudo crictl inspect <container-id>
sudo ls /var/log/pods
sudo vi /etc/kubernetes/manifests/kube-apiserver.yaml
```

Inspect the manifest for image, command and flag typos, certificate and
kubeconfig paths, matching volume mounts and host paths, and probe ports. Choose
the manifest matching the affected component. Repair it yourself for exam
practice; the kubelet should notice and recreate the static pod automatically.
Wait and verify rather than relying on `kubectl` to restart a static pod.

For a reset, or if you need to recover without solving the exercise:

```bash
sudo bash control-plane-lab.sh status
sudo bash control-plane-lab.sh restore
```

Restore uses the saved original even if the API is down. It refuses to overwrite
a manifest you edited after injection. If you have reviewed those edits and
intentionally want to discard them, use `restore --force` and type `RESTORE`.
If the state is incomplete (for example, after an interrupted injection),
inspect the files in `/var/lib/day38-control-plane-lab` and restore the original
manually. Do not delete the backup before confirming recovery.

Verify recovery with `kubectl get nodes`, `kubectl get pods -n kube-system`,
`sudo crictl ps -a`, and, for the workload exercises,
`kubectl get deployment,replicaset,pods -l app=day38-practice -o wide`.
Wait for the component and the workload to recover; inspect logs if they do not.
Then remove only the practice deployment and the saved lab state:

```bash
kubectl delete deployment day38-practice --ignore-not-found
sudo rm -r -- /var/lib/day38-control-plane-lab
```

Deleting the lab state is necessary before starting another scenario. Do not
remove it until recovery is verified.

## Test the scripts without a cluster

Run `bash test-control-plane-lab.sh` on a Linux host with Bash and GNU core
utilities. The tests use temporary fixture manifests; they do not modify
Kubernetes manifests or contact a cluster.