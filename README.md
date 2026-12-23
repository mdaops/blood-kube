# kube

A typed Kubernetes client for [Blood](https://github.com/anomalyco/blood) 0.0.19. The shape follows Rust's `kube-rs`
(`Api<K>`, a `Resource` trait); the words follow Go's `client-go` and the Kubernetes docs.

```rust
let maps: kube.Api<kube.core.v1.ConfigMap> = kube.Api.namespaced("default")
let one = maps.get("settings")?
let all = maps.list_all(std.Default.default())?
let saved = maps.apply(one, kube.ApplyOptions { field_manager: "my-tool" })?
```

Any type works: derive `std.Json` and add two short `impl`s, as in `examples/site/site.blood`. For types known only at run time,
`kube.Api.dynamic` keeps the raw JSON.

## Types

`kube/generated` holds the 29 kinds listed in `kube/types.txt` and everything inside them, 317 types in all. They are
tested against the filled-in samples Kubernetes uses for its own.

Generate more, for your cluster's version or from any CRD:

```sh
blood build kube_gen.main -o ./kube-gen
kubectl get --raw /openapi/v2 > swagger.json
./kube-gen --out mytypes --namespace my --openapi swagger.json storage/v1/VolumeAttachment
kubectl get crd certificates.cert-manager.io -o yaml > certificates.yaml
./kube-gen --out mytypes --namespace my --crd certificates.yaml
```

- `podIP` becomes `pod_ip`, and a name that is a Blood keyword gets an underscore: `type_`.
- Optional fields are `Option`, except that an absent list or map is an empty one.
- A quantity such as `500m` and a time are text. Fields that can hold anything, or that contain themselves, are
  `kube.Json`.
- Generate everything that shares types in one run, because each run is separate.

| Go | Here |
|---|---|
| `Get`, `List`, `Create`, `Update`, `Delete` | `get`, `list`, `create`, `replace`, `delete` |
| `Get` + `IsNotFound` | `get_opt` |
| `UpdateStatus` | `replace_status`, `patch_status`, `apply_status` |
| `Patch(ApplyPatchType)` | `apply` |
| `Watch` | `watch`, one connection, no reconnecting |
| `apierrors.IsConflict` | `e.is_conflict()` |
| dynamic client | `Api.dynamic` |
| fake clientset | `kube.Server.Memory` |

## Writing an operator

`kube.runtime` is the part Go's controller-runtime plays. `examples/site` is a small operator that shows each part,
and `examples/sync` is a useful one, which copies Secrets and ConfigMaps between namespaces:

```rust
let c: kube.runtime.Controller<Site> = kube.runtime.Controller { api: sites, owns: [config_maps] }
kube.runtime.run(c) { ask => try reconcile(ask) }?
```

| Go | Here |
|---|---|
| `Reconciler`, `ctrl.Result` | the callback, `Action.Done` or `.RequeueAfter` |
| `For`, `Owns`, `Watches` | `api`, `owns`, `watches` |
| `SetControllerReference` | `controlled_by` |
| `controllerutil` finalizers | `finalized` |
| leader election | `elected` |
| `Manager`, `SetupSignalHandler` | `serve` |
| `EventRecorder` | `record` |
| informer | `follow` |

- Each watched type has a task and a connection. One worker does the reconciling, one object at a time.
- The callback gets the object as last seen, which can be a moment out of date, or `.None` once it has gone. It isn't
  called until everything has been listed, so `.None` never means "not seen yet".
- Owner references only work within a namespace. Across them, put the owner's `namespace/name` in an annotation and use
  `Link.Annotation`.
- Dropped watches resume, expired ones list again, and an object that fails is retried with growing waits.
- Until the first list works, a 403 or 404 ends the program, because the permissions or the type are probably missing.

Tests run operators on a simulated clock: provide `kube.Server.Memory`, `std.tasks.Tasks.Deterministic` and
`std.tasks.SimClock`, as `examples/site/operator_tests.blood` does. Layers with state must keep it in a `Channel`, because the
simulator has no mutexes.

## Connecting

In a pod, with its service account:

```rust
provide { std.sys.Host, http.DnsLookup } {
    let config = kube.Config.in_cluster()?
    provide { kube.ClusterRoots } { provide { kube.Server.Live(config) } {
        // use kube.Api here
    } }
}
```

From your own machine, with your kubeconfig:

```rust
provide { std.sys.Host, http.DnsLookup, openssl.Sys } {
    let c = kubeconfig.load(.None)?
    provide { kubeconfig.Server(c) } {
        // use kube.Api here
    }
}
```

That handles client certificates, tokens, and the login commands EKS, GKE and AKS use. It refuses what it can't honour:
proxies, impersonation and keys with a passphrase. It needs OpenSSL 3, so it lives in packages of its own, `openssl` and
`kubeconfig`, and yours must say `allow_ffi: true` to use them.

`examples/site/main.blood` also shows `kubectl proxy`, and HTTPS with your own CA and token files. The token is read again for
every request, since Kubernetes replaces it. `examples/site/deploy/` has a Dockerfile, a Job and a minimal Role:

```sh
docker build -f examples/site/deploy/Dockerfile -t kube-demo .
kind load docker-image kube-demo
kubectl apply -f examples/site/site-crd.yaml -f examples/site/deploy/rbac.yaml
kubectl apply -f examples/site/deploy/job.yaml && kubectl logs -f job/kube-demo
```

## Three safety choices

- `replace` needs the resource version you read. Without one it could silently undo someone else's change.
- An empty name is refused before sending, because `DELETE` without a name deletes the whole collection.
- A token is never sent without TLS, and only the cluster's own CA is trusted.

## Testing

```sh
blood test
```

Code that `needs { kube.Server }` runs unchanged on `kube.Server.Memory`. `examples/site` checks the fake against output
recorded from Kubernetes 1.38. To repeat that on a **test** cluster (it creates and deletes `demo-*` objects):

```sh
kubectl apply -f examples/site/site-crd.yaml
kubectl proxy --port=8001 &
blood build demo.main -o ./kube-demo && ./kube-demo http://127.0.0.1:8001 default
```

To run the sample operator against kwok or kind, with `kubectl` pointing at the cluster:

```sh
sh examples/site/e2e.sh
sh examples/sync/e2e.sh
```

## Limits

- `kube.Server.Live`, which `examples/site` uses in a pod, relies on Blood's own TLS: unaudited pre-alpha
  code that speaks TLS 1.3 and nothing older. `kubeconfig.find` uses OpenSSL in a pod and out of one, as `examples/sync`
  does, at the price of needing `libssl` in the image.
- `replace` drops fields your type doesn't model, as in Go. Use `apply` or `patch` for types you don't own.
- Nothing writes a CRD from a Blood type yet, so `Site` is still described twice.
- One connection per call, with no pooling, and no automatic retries.
- One worker per controller, and no metrics or health endpoints yet.
- `reconcile` has no shared cache to read other types from, so it asks the server each time.
- The fake doesn't check schemas, set defaults, run controllers or delete owned objects. It knows merge patch and
  apply, not strategic or JSON patch, and only `apply` takes ownership of fields.
