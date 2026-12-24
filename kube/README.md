# kube

A typed Kubernetes client: the part of blood-kube that plays Go's `client-go`, or kube-rs's `kube-client` and
`kube-core`. The operator runtime lives in [`runtime/`](runtime/).

```rust
let config_maps: kube.Api<kube.core.v1.ConfigMap> = kube.Api.namespaced("default")
let settings = config_maps.get("settings")?
let list = config_maps.list_all(std.Default.default())?
let applied = config_maps.apply(settings, kube.ApplyOptions { field_manager: "my-tool" })?
```

## Verbs

| Go | Here |
|---|---|
| `Get`, `List`, `Create`, `Update`, `Delete` | `get`, `list`, `create`, `replace`, `delete` |
| `Get` + `IsNotFound` | `get_opt` |
| `UpdateStatus` | `replace_status`, `patch_status`, `apply_status` |
| `Patch(ApplyPatchType)` | `apply` |
| `Watch` | `watch`: one connection, no reconnecting |
| `apierrors.IsConflict` | `e.is_conflict()` |
| `GetScale`, `UpdateScale` | `get_scale`, `set_scale` |
| `kubectl rollout restart` | `restart` |
| `EvictV1` | `evict` |
| `GetLogs` | `logs`, `log_stream` |
| `resource.Quantity` | `Quantity`: `parse`, `add`, `times`, and comparing |
| dynamic client | `Api.dynamic` |
| fake clientset | `kube.Server.Memory` |

## Types

[`generated/`](generated/) holds the 29 kinds listed in [`types.txt`](types.txt) and everything inside them, 317 types
in all. They are tested against the filled-in samples Kubernetes uses for its own.

Generate more with [`kube-gen`](../kube-gen/), for your cluster's version or from any CRD.

## Your own types

Derive `std.Json` and add two short `impl`s, as in [`examples/site/site.blood`](../examples/site/site.blood). Derive
`kube.Schema` too, and `kube.crd<Site>(...)` writes the CustomResourceDefinition, as Go's `controller-gen` and kube-rs's
`CustomResource` do:

```rust
/// Doc comments become what `kubectl explain` shows.
@derive(std.Json, Eq, kube.Schema)
pub struct SiteSpec {
    /// The name it answers to.
    @kube.Schema(pattern: "^[a-z.]+$", immutable: true) pub host: str,
    @kube.Schema(min: 0, max: 50) pub replicas: i64 = 1,
}
```

- A field is required unless it has a default or is an `Option`. An enum whose variants hold nothing becomes a list of
  choices.
- A field's default (`= 1`) becomes the CRD's, so the server fills it in and `kubectl` shows it. An enum's needs
  saying again: `@kube.Schema(default: "Free")`. `kube.schema_fits` in a test catches two that differ.
- A field renamed for JSON needs `@kube.Schema(rename: "podIP")` as well as `@std.Json(rename: "podIP")`, because one
  derive can't see the other's settings. `kube.schema_fits(example)` in a test catches a mismatch.
- Types that `kube-gen` wrote don't have a schema yet. Use `kube.Json` for a field that holds one.

### Several versions

When a type has to change but people still use the old one, describe both, and store one of them:

```rust
let versions = [kube.crd_version<Site>(true), kube.crd_version<v1alpha1.Site>(false)]
kube.crd_with(versions, [], .Some(kube.Converter { ns: "default", service: "site-operator" }))?
```

Kubernetes then asks your program to convert, through `convert` in the same layer as your
[admission webhooks](runtime/#admission-webhooks). `kube.converted` does the parts that are always the same.
[`examples/site/v1alpha1.blood`](../examples/site/v1alpha1.blood) is a whole example.

- While your program is down, nobody can use a version other than the stored one, not even to read it.
- Converting there and back must lose nothing. If one version can't hold something, keep it in an annotation.
- Changing which version is stored doesn't rewrite objects saved before. Save each one again before you remove the old
  version.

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

The token is read again for every request, because Kubernetes rotates it. To connect from your own machine with a
kubeconfig, use [`kubeconfig`](../kubeconfig/). [`examples/site/main.blood`](../examples/site/main.blood) also shows
`kubectl proxy`, and HTTPS with your own CA and token files.

## Safety choices

- `replace` needs the resource version you read. Without one it could silently undo someone else's change.
- An empty name is refused before sending, because `DELETE` without a name deletes the whole collection.
- A token is never sent without TLS, and only the cluster's own CA is trusted.

## Testing with the fake

Code that `needs { kube.Server }` runs unchanged on `kube.Server.Memory`. The fake is checked against output recorded
from Kubernetes 1.38 (in [`testdata/`](testdata/)). To repeat that recording on a **test** cluster (it creates and
deletes `demo-*` objects):

```sh
kubectl apply -f examples/site/site-crd.json
kubectl proxy --port=8001 &
blood build demo.main -o ./kube-demo && ./kube-demo http://127.0.0.1:8001 default
```

## Limits

- `kube.Server.Live` relies on Blood's own TLS: unaudited pre-alpha code that speaks TLS 1.3 and nothing older.
- `replace` drops fields your type doesn't model, as in Go. Use `apply` or `patch` for types you don't own.
- `kube.Server.Live` opens a connection for every call. [`kubeconfig`](../kubeconfig/) reuses them. For retries and a rate limit, wrap the server in
  [`kube.runtime.RateLimiter`](runtime/rate_limiter.blood).
- The fake doesn't check schemas, set defaults, run controllers or delete owned objects. It knows merge patch and
  apply, not strategic or JSON patch, and only `apply` takes ownership of fields.
