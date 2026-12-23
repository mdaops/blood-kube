# sync

An operator that keeps copies of Secrets and ConfigMaps in other namespaces. Share one with a label and a list:

```yaml
metadata:
  name: registry-login
  namespace: platform
  labels: {sync.example.com/share: "true"}
  annotations: {sync.example.com/to: "team-a, web-*"}
```

Copies follow every change, new namespaces get theirs when they appear, and copies go when the original is deleted or
stops being shared, even if that happened while the operator was down.

What it won't do:

- Touch an object that isn't marked as its own copy. If the name is taken, `kubectl describe` on the original says so.
- Write to a namespace that starts with `kube-`.
- Share from a namespace that isn't in `--sources`. This matters: anyone who can write in one of those can put a Secret
  into any other namespace.
- Act on a list it can't read. A typo leaves the copies as they are.
- Copy labels and annotations, or tokens that belong to one namespace.

It needs to read and write every Secret in the cluster, because Kubernetes can't limit access by label.

```sh
blood build sync_operator.main -o ./sync-operator
./sync-operator --sources platform --namespace default     # from here, with your kubeconfig
sh examples/sync/e2e.sh                                    # its checks, on a test cluster
```

`deploy/` has a Dockerfile, and everything for running it in the cluster.
