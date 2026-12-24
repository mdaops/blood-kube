# Examples

| Example | What it shows | Run with |
|---|---|---|
| [`sync`](sync/) | A useful operator: copies Secrets and ConfigMaps to other namespaces | `blood build sync_operator.main` |
| [`job-queue`](job-queue/) | Holds Jobs back until there's room for them. The one that works the runtime hardest | `blood build job_queue.main` |
| [`site`](site/) | A small made-up `Site` operator that uses each runtime feature, and a check of the fake against a real API server | `blood build demo.main` |
| [`site-local`](site-local/) | The `site` demo run from your machine with your kubeconfig | `blood build demo_local.main` |

**The end-to-end scripts and demos create and delete objects.** Check `kubectl config current-context` first and only
use a throwaway cluster, such as one from `kind create cluster`.

```sh
sh examples/sync/e2e.sh
sh examples/site/e2e.sh
sh examples/job-queue/e2e.sh            # needs real nodes, and the image loaded first
sh examples/job-queue/scale.sh 5000     # needs pretend nodes, such as kwok's
sh examples/site-local/pods-e2e.sh      # needs real nodes, so not kwok
sh examples/site/webhooks-e2e.sh        # the same, and the image loaded first
```

## Running `site` in a pod

[`site/deploy/`](site/deploy/) has a Dockerfile, a Job and a minimal Role.

```sh
docker build -f examples/site/deploy/Dockerfile -t kube-demo .
kind load docker-image kube-demo
kubectl apply -f examples/site/site-crd.json -f examples/site/deploy/rbac.yaml
kubectl apply -f examples/site/deploy/job.yaml && kubectl logs -f job/kube-demo
```
