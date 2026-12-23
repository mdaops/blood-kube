# kube.runtime

Controllers for writing operators: the part Go's `controller-runtime` plays, or kube-rs's `kube-runtime`.

```rust
let c: kube.runtime.Controller<Site> = kube.runtime.Controller { api: sites, owns: [config_maps] }
kube.runtime.run(c) { req, cache => try reconcile(req, cache) }?
```

| Go | Here | File |
|---|---|---|
| `Reconciler`, `ctrl.Result` | the callback, `Action.Done` or `.RequeueAfter` | [`controller.blood`](controller.blood) |
| `For`, `Owns`, `Watches` | `api`, `owns`, `watches` | [`controller.blood`](controller.blood) |
| work queue | | [`queue.blood`](queue.blood) |
| `SetControllerReference` | `controlled_by` | [`controller.blood`](controller.blood) |
| `controllerutil` finalizers | `finalized` | [`finalizer.blood`](finalizer.blood) |
| leader election | `elected` | [`leader.blood`](leader.blood) |
| `Manager`, `SetupSignalHandler` | `serve` | [`serve.blood`](serve.blood) |
| `EventRecorder` | `record` | [`event.blood`](event.blood) |
| informer | `follow` | [`follow.blood`](follow.blood) |
| lister, cached client | `Cache` | [`cache.blood`](cache.blood) |

## How it behaves

- Each watched type has a task and a connection. One worker does the reconciling, one object at a time.
- The callback gets the object as last seen, which can be a moment out of date, or `.None` once it has gone. It isn't
  called until everything has been listed, so `.None` never means "not seen yet".
- Owner references only work within a namespace. Across namespaces, put the owner's `namespace/name` in an annotation
  and use `Link.Annotation`.
- Dropped watches resume, expired ones list again, and an object that fails is retried with growing waits.
- Until the first list works, a 403 or 404 ends the program, because the permissions or the type are probably missing.
- `serve` stops on `SIGTERM` and hands over the lease before exiting.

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
- It can be a moment out of date, and doesn't yet show what `reconcile` just wrote. "Already exists" may mean your own
  object, so check with the server, and do the same before deleting something because its owner has gone.
  [`examples/sync`](../../examples/sync/) does both.
- To call a `reconcile` on its own in a test, fill a cache with `Cache.load(controller)`.

## Testing

Tests run operators on a simulated clock: provide `kube.Server.Memory`, `std.tasks.Tasks.Deterministic` and
`std.tasks.SimClock`, as [`examples/site/operator_tests.blood`](../../examples/site/operator_tests.blood) does. Layers
with state must keep it in a `Channel`, because the simulator has no mutexes.

## Limits

- One worker per controller.
- No metrics or health endpoints.
- Each controller has a cache of its own, so two that keep the same type both watch and store it.
