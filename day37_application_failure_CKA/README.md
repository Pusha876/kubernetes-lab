# Kubernetes Application Troubleshooting Lab

This lab uses [Piyush Sachdeva's fork](https://github.com/piyushsachdeva/example-voting-app) of Docker's Example Voting App. Its Kubernetes manifests contain intentional errors for troubleshooting practice.

The application path is **vote -> Redis -> worker -> PostgreSQL -> result**. A healthy Pod alone does not prove that the Services, network policies, or application flow work.

## 1. Deploy the application

Log in to a cluster with `kubectl` configured and a network plugin that enforces Kubernetes NetworkPolicies. Use a disposable lab cluster and the `default` namespace for the commands below.

```bash
kubectl get nodes
kubectl config set-context --current --namespace=default
git clone https://github.com/piyushsachdeva/example-voting-app
cd example-voting-app
kubectl create -f k8s-specifications/
```

`kubectl create` can create some resources even if another manifest fails validation. Read all output before continuing. Manifest contents and container images may change upstream, so compare the errors and values below with the files and running Pods in your clone.

## 2. Establish what is broken

```bash
kubectl get deployments,pods,services -o wide
kubectl get events --sort-by=.metadata.creationTimestamp
kubectl get endpoints
kubectl get networkpolicy
```

For an unhealthy Pod, investigate its events and logs rather than immediately restarting it:

```bash
kubectl describe pod <pod-name>
kubectl logs <pod-name>
kubectl logs <pod-name> --previous
```

`--previous` is useful when the container has restarted. Follow the dependency named in the error, such as Redis or PostgreSQL. A `CrashLoopBackOff` describes repeated failures; it is not the root cause.

## 3. Fix invalid manifests and Redis connectivity

### Manifest validation

One lab run reported `apiVersion not set` for `networkpolicy.yaml`. Add `apiVersion: networking.k8s.io/v1` at the top of that file. Do not bypass validation: a manifest without an API version cannot create a usable policy.

Another lab run reported that a `nodePort` cannot be used with a `ClusterIP` Redis Service. If your `redis-service.yaml` has this error, remove the `nodePort` field and keep Redis as `ClusterIP` on port `6379`. Redis is an internal dependency and does not need external exposure.

The current fork may already have the Redis Service corrected. After editing a file, use `kubectl apply -f <file>`; unlike `create`, this can update resources that were already created.

### Redis network policy

The fork's policy selects Redis Pods but permits ingress only from Pods labeled `app: frontend`. The `vote` and `worker` Pods use `app: vote` and `app: worker`, so that policy blocks both from Redis when enforced. An invalid policy is not enforced because it was not created.

Inspect the policy and labels:

```bash
kubectl describe networkpolicy access-redis
kubectl get pods --show-labels
kubectl describe service redis
kubectl get endpoints redis
```

Edit `k8s-specifications/networkpolicy.yaml` to allow the two actual Redis clients on TCP port 6379:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: access-redis
spec:
  podSelector:
    matchLabels:
      app: redis
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:
            matchExpressions:
              - key: app
                operator: In
                values: [vote, worker]
      ports:
        - protocol: TCP
          port: 6379
```

Apply and verify the policy:

```bash
kubectl apply -f k8s-specifications/networkpolicy.yaml
kubectl describe networkpolicy access-redis
kubectl get endpoints redis
kubectl get pods -l app=worker
```

Endpoints show that a Service selects Pods; they do not prove that a NetworkPolicy permits traffic. Check worker and vote logs and test the full voting flow after the fixes. If workers remain in backoff after fixing the underlying dependency, inspect their logs again; if appropriate, restart them and check the rollout:

```bash
kubectl rollout restart deployment/worker
kubectl rollout status deployment/worker
```

## 4. Fix Service selectors and ports

Inspect both web Services and compare their selectors and target ports with the Pods:

```bash
kubectl describe service vote
kubectl describe service result
kubectl get pods --show-labels
kubectl get endpoints vote result
kubectl get deployment vote result -o yaml
```

- **Result selector:** The fork's `result-service.yaml` selects `app: results`, but the result Pod is labeled `app: result`. Change the Service's `spec.selector.app` to `result`. An empty result endpoint is a clue that the selector does not match.
- **Vote target port:** The fork's `vote-service.yaml` uses `targetPort: 8080`, while the current fork's vote container configuration declares port `80` and its Dockerfile starts the app on port `80`. For that version, change `targetPort` to `80`. The lab screenshots show an earlier endpoint using `8080`; verify the port the **actual running image** listens on before changing it. `containerPort` is metadata and does not configure the application listener. A Service can have an endpoint even when its target port is wrong.

Save changes in the cloned manifests and apply them:

```bash
kubectl apply -f k8s-specifications/vote-service.yaml
kubectl apply -f k8s-specifications/result-service.yaml
kubectl get services vote result
kubectl get endpoints vote result
```

The lab's Services expose vote as `5000:31000/TCP` and result as `5001:31001/TCP`: the first number is the Service port, and the second is the NodePort. The target port is the port on the application Pod. Port 80 on the VM is not the NodePort.

## 5. Troubleshoot access from a home browser

In the lab, both NodePorts returned HTTP 200 when tested against the VM's internal IP, while connections from home timed out. UFW was inactive. This confirms local NodePort access but does not by itself identify the external firewall rule responsible.

On the VM, find its internal IP and test the NodePorts (replace the placeholder with the VM's actual internal address):

```bash
hostname -I
curl -v --connect-timeout 5 http://<VM_INTERNAL_IP>:31000
curl -v --connect-timeout 5 http://<VM_INTERNAL_IP>:31001
sudo ufw status
```

If these fail, revisit the Service endpoints, target ports, Pod logs, and cluster networking. NodePort traffic can be handled by kube-proxy without a listening process appearing in `ss`.

If local tests succeed but external tests fail:

1. In **Compute Engine -> VM instances**, confirm that the node has an external IP and note its VPC network and network tags.
2. In **VPC network -> Firewall**, configure an **ingress allow** rule targeting that VM on the correct VPC. Allow TCP ports `31000,31001` from your home public IPv4 address with a `/32` prefix. Do not use the home computer's private address as the source.
3. Check higher-priority VPC or hierarchical firewall policies and any VM-level firewall rules. UFW being inactive does not rule out other firewall mechanisms.
4. From Windows at home, test the VM's external IP:

   ```powershell
   Test-NetConnection -ComputerName <VM_EXTERNAL_IP> -Port 31000
   Test-NetConnection -ComputerName <VM_EXTERNAL_IP> -Port 31001
   ```

`TcpTestSucceeded: True` confirms the TCP connection. Ping may time out even when TCP is permitted because ICMP is separate. GCP firewalls are stateful, so response traffic for an allowed connection does not require a separate egress rule.

## 6. Verify end to end

Confirm all Deployments are available and the Services have endpoints:

```bash
kubectl get deployments,pods,services
kubectl get endpoints vote result redis db
```

Open `http://<VM_EXTERNAL_IP>:31000` for voting and `http://<VM_EXTERNAL_IP>:31001` for results. Submit a vote and confirm that the results update. If a page loads but voting fails, inspect the vote and worker logs and recheck Redis and PostgreSQL connectivity; a successful page load alone is not an end-to-end test.

This lab exposes HTTP without authentication. Restrict access to your own IP, remove the temporary firewall rule when finished, and do not use these manifests as a production deployment. PostgreSQL uses `emptyDir` in the fork, so its data is not durable across Pod replacement.