# Kubernetes Monitoring, Logging, and Alerting

Kubernetes exposes several sources of operational data: resource metrics, container logs, cluster events, and component logs. Together, they help identify unhealthy workloads and cluster-level problems.

## 1. Install and use Metrics Server

Metrics Server collects current CPU and memory usage from the kubelet on each node and exposes it through the Metrics API. `kubectl top` and the Horizontal Pod Autoscaler read from this API.

Metrics Server keeps only recent values in memory. It does not provide long-term storage, dashboards, or alerting; use a monitoring system such as Prometheus for those requirements.

Metrics Server is not installed by default on kind or kubeadm clusters. This repository's [Day 16 manifest](../day16_requests_and_limits/metrics-server.yaml) enables the `--kubelet-insecure-tls` option required by these lab environments:

```bash
kubectl apply -f ../day16_requests_and_limits/metrics-server.yaml
kubectl get pods -n kube-system -l k8s-app=metrics-server
```

After Metrics Server is ready, inspect node and Pod resource usage:

```bash
kubectl top nodes
kubectl top pods -A
kubectl top pods --sort-by=cpu
kubectl top pods --sort-by=memory -l env=prod
kubectl top pod <pod-name> --containers
```

## 2. Read application logs

Containers write application logs to standard output and standard error. The container runtime stores the logs on the node, and `kubectl logs` reads them through the kubelet.

```bash
kubectl logs <pod-name>
kubectl logs <pod-name> -c <container-name>
kubectl logs <pod-name> --all-containers
kubectl logs -f <pod-name>
kubectl logs <pod-name> --previous
kubectl logs <pod-name> --tail=20 --since=10m
kubectl logs -l app=nginx
kubectl logs deployment/<deployment-name>
```

Use `--previous` to inspect the logs from a container instance that restarted. Search and save matching output with:

```bash
kubectl logs <pod-name> | grep -i error > /tmp/errors.txt
```

On the node, container log files are normally stored under `/var/log/pods/` and `/var/log/containers/`. If the API server is unavailable and `kubectl` cannot connect, inspect the container directly with `crictl`:

```bash
sudo crictl ps -a
sudo crictl logs <container-id>
```

## 3. Inspect Kubernetes events

Events record scheduling, health, image pull, and other state changes:

```bash
kubectl describe pod <pod-name>
kubectl get events --sort-by=.metadata.creationTimestamp
kubectl get events -A --field-selector type=Warning
```

The Pod's events appear at the end of the `kubectl describe` output. Events are retained for a limited time, so investigate them while troubleshooting rather than treating them as permanent logs.

## 4. Check cluster component logs

| Component | How it runs on a kubeadm cluster | Where to find the logs |
| --- | --- | --- |
| kube-apiserver, etcd, kube-scheduler, kube-controller-manager | Static Pods | `kubectl logs -n kube-system <pod-name>` or `crictl logs` |
| kube-proxy, CoreDNS, CNI plugin | Pods managed by a DaemonSet or Deployment | `kubectl logs -n kube-system <pod-name>` |
| kubelet | systemd service | `sudo journalctl -u kubelet` |
| containerd | systemd service | `sudo journalctl -u containerd` |

For a kubelet installed as a systemd service:

```bash
sudo systemctl status kubelet
sudo journalctl -u kubelet -f
sudo journalctl -u kubelet --since "10 minutes ago" --no-pager | tail -50
```

## 5. Check node health

Start with node status, then inspect the node's conditions, taints, allocated resources, and recent events:

```bash
kubectl get nodes
kubectl describe node <node-name>
```

## 6. Monitoring and alerting recap

- `kubectl top` provides a current snapshot of CPU and memory usage.
- `kubectl logs` and `journalctl` provide application and service logs.
- Kubernetes events explain recent state changes but are not a durable audit trail.
- Production monitoring should retain metrics, visualize trends, and alert on actionable conditions. Prometheus, Grafana, and Alertmanager are common options.