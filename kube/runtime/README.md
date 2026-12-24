# kube.runtime

Controllers for writing operators: the part Go's `controller-runtime` plays, or kube-rs's `kube-runtime`.

```rust
let controller: kube.runtime.Controller<Site> = kube.runtime.Controller { api: sites, owns: [config_maps] }
kube.runtime.run(controller) { req, cache => try reconcile(req, cache) }?
```

| Go | Here | File |
|---|---|---|
| `Reconciler`, `ctrl.Result` | the callback, `Action.Done` or `.RequeueAfter` | [`controller.blood`](controller.blood) |
| `For`, `Owns`, `Watches` | `api`, `owns`, `watches` | [`controller.blood`](controller.blood) |
| `MaxConcurrentReconciles` | `Workers` | [`controller.blood`](controller.blood) |
| work queue | | [`queue.blood`](queue.blood) |
| `SetControllerReference` | `controller_reference` | [`controller.blood`](controller.blood) |
| `controllerutil` finalizers | `finalizer` | [`finalizer.blood`](finalizer.blood) |
| leader election | `run_leader_election` | [`leader_election.blood`](leader_election.blood) |
| `Manager`, `SetupSignalHandler` | `serve` | [`serve.blood`](serve.blood) |
| `EventRecorder` | `publish_event` | [`event.blood`](event.blood) |
| informer | `watcher` | [`watcher.blood`](watcher.blood) |
| Prometheus metrics | `Metrics` | [`metrics.blood`](metrics.blood) |
| `healthz`, metrics server | `serve(config, .Some(8080))` | [`health.blood`](health.blood) |
| admission webhooks, `admission.Handler` | `Admission`, `serve_with_webhooks` | [`admission.blood`](admission.blood) |
| client QPS and burst | `RateLimiter` | [`rate_limiter.blood`](rate_limiter.blood) |
| lister, cached client | `Cache` | [`cache.blood`](cache.blood) |
| shared informer factory | `SharedInformers` | [`informers.blood`](informers.blood) |

## How it behaves

- Each watched type has a task and a connection. `run` reconciles one object at a time. `Workers` does several.
- `debounce_ms` in `Controller` turns a burst of changes into one reconcile. Set it when many linked objects change
  together: with 5,000 Jobs in a queue it saved nine tenths of the work.
- An object is never reconciled twice at once. If it changes meanwhile, it comes up again.
- The callback gets the object as last seen, which can be a moment out of date, or `.None` once it has gone. It isn't
  called until everything has been listed, so `.None` never means "not seen yet".
- Owner references only work within a namespace. Across namespaces, put the owner's `namespace/name` in an annotation
  and use `Link.Annotation`. `Link.Label` finds an owner by the name in a label. Go and kube-rs take a function here,
  which Blood can't store.
- Dropped watches resume, expired ones list again, and an object that fails is retried with growing waits.
- Until the first list works, a 403 or 404 ends the program, because the permissions or the type are probably missing.
- `serve` stops on `SIGTERM` and hands over the lease before exiting.

## Several workers

Blood can't run a caller's closure in several tasks, so you start the tasks, and each one calls `work`:

```rust
let workers = kube.runtime.Workers.open(controller)?
defer kube.runtime.Workers.close(move workers)
let max_concurrent_reconciles: u64 = 4
std.tasks.all_n<(), kube.Error>(max_concurrent_reconciles, max_concurrent_reconciles) { worker => try workers.work(worker) { req, cache => try reconcile(req, cache) } }?
```

Number 0 also does the watching, so there must be one.

## Reading from the cache

A watch with `keep: true` holds its objects in memory, so `reconcile` can read them without asking the server:

```rust
let namespaces = kube.runtime.Watch { resource: namespace_type, to: .Everyone, keep: true }

cache.get<kube.core.v1.Namespace>("", "team-a")?     // one, or .None
cache.list<kube.core.v1.Namespace>()?                // all of them
cache.linked<kube.core.v1.Secret>("home", "login")?  // those whose link leads to home/login
```

- `reconcile` isn't called until every kept type has been listed.
- The cache holds only what matches the watch's selector. Reading a type that isn't kept is an error, not an empty
  answer, and only one watch can keep a type.
- It can change between two reads. It can be a moment out of date, and doesn't yet show what `reconcile` just wrote. "Already exists" may mean your own
  object, so check with the server, and do the same before deleting something because its owner has gone.
  [`examples/sync`](../../examples/sync/) does both.
- To call a `reconcile` on its own in a test, fill a cache with `Cache.load(controller)`, and end it with
  `Cache.close`.

### Sharing it between controllers

Two controllers that keep the same type can watch and store it once:

```rust
let informers = kube.runtime.SharedInformers.open([kube.runtime.Informer { resource: namespace_type }])?
defer kube.runtime.SharedInformers.close(move informers)
```

Run `informers.watch()` in a task next to the controllers, and open each one with `Workers.open_sharing(controller, informers)`. Without
that task they wait for ever. A controller uses the shared copy when its own watch has the same type, selector and
namespace, and `reconcile` reads it in the same way. [`examples/sync`](../../examples/sync/operator.blood) does this.

## Metrics, health and limits

```rust
provide { kubeconfig.Server(connection), kube.runtime.LogToStderr, kube.runtime.Metrics.Live } {
    kube.runtime.serve(leader_election, .Some(8080)) {
        // `work` provides `kube.runtime.RateLimiter(20, 30, 5)` around its controllers
        try work()
    }?
}
```

- `/healthz`, `/readyz` and `/metrics` are on that port, whether or not this copy leads. They have no sign-in, so limit
  who can reach the port if that matters to you.
- The metric names are those of `controller-runtime`: `controller_runtime_reconcile_total`,
  `controller_runtime_reconcile_errors_total`, `controller_runtime_reconcile_time_seconds`, `controller_runtime_active_workers`,
  `workqueue_depth`,
  `leader_election_master_status` and `rest_client_requests_total`. Add your own through `Metrics`. Provide
  `Metrics.Null` to keep none.
- `RateLimiter(qps, burst, retries)` spaces calls out, waits when the server is busy, and retries reads whose
  connection failed. Keep the election outside it.

## Admission webhooks

Kubernetes can send your program an admission request before it saves an object. Handle them in a layer:

```rust
layer Rules: kube.runtime.Admission {
    fn handle(req: kube.runtime.AdmissionRequest) -> kube.runtime.AdmissionResponse {
        let site = try { req.read<Site>()? } catch { err => return .Denied(err.describe()) }
        if site.spec.host == "example.com" { return .Denied("pick a real host") }
        site.spec.host = std.text.ascii_lower_str(site.spec.host)
        try { req.patched(site)? } catch { err => .Denied(err.describe()) }
    }
}
```

The responses are `.Allowed`, `.Denied` and `.Patched`, and `with_warnings` adds warnings to any of them. `req.patched` sends only what you changed, so fields your
type doesn't know about stay. Provide the layer around `serve_with_webhooks(leader_election, port, .Some(WebhookOptions {}), work)`,
which serves on port 9443 with the `tls.crt` and `tls.key` in `/tls`.

- Every copy gets requests, not only the leader.
- Each copy handles up to 8 requests at once: set `workers` in `WebhookOptions` for more or fewer. The rest wait, and past 1,000
  they get a 503.
- A renewed certificate is picked up within about ten seconds of the files changing. A second server takes over the same
  listener, and the first goes on for five seconds with the connections it has. Then it closes them, idle ones too, where
  Go would keep them. RSA, P-256, P-384 and Ed25519 keys work.
- To use a web server of your own, pass what's posted to `handle_review(path, body)`, and send back what it returns.
- The same layer can `convert` between the versions of a type: see [`kube`](../README.md#several-versions).
- [`examples/site`](../../examples/site/) has two webhooks and a conversion, the configuration for them, and a script that tries them.

Use limits in the CRD (`@kube.Schema`) where they will do. Those work even when your program is down.

## Leader election

Two copies never lead at once: [`leader_election_proof_tests.blood`](leader_election_proof_tests.blood) proves it for a model of the
election that uses the real timing decisions, and lists what it takes for granted. In practice, keep the gap between
`renew_deadline_ms` and `lease_duration_ms` longer than your work takes to stop once it's cancelled. The defaults leave 5 seconds.

## Testing

Tests run operators on a simulated clock: provide `kube.Server.Memory`, `std.tasks.Tasks.Deterministic` and
`std.tasks.SimClock`, as [`examples/site/operator_tests.blood`](../../examples/site/operator_tests.blood) does. Layers
with state must keep it in a `Channel`, because the simulator has no mutexes.

## Limits

- A controller always watches its own main type itself, even if a shared cache keeps the same.
