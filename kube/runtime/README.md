# kube.runtime

Controllers for writing operators: the part Go's `controller-runtime` plays, or kube-rs's `kube-runtime`.

```rust
let c: kube.runtime.Controller<Site> = kube.runtime.Controller { api: sites, owns: [config_maps] }
kube.runtime.run(c) { ask => try reconcile(ask) }?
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

## How it behaves

- Each watched type has a task and a connection. One worker does the reconciling, one object at a time.
- The callback gets the object as last seen, which can be a moment out of date, or `.None` once it has gone. It isn't
  called until everything has been listed, so `.None` never means "not seen yet".
- Owner references only work within a namespace. Across namespaces, put the owner's `namespace/name` in an annotation
  and use `Link.Annotation`.
- Dropped watches resume, expired ones list again, and an object that fails is retried with growing waits.
- Until the first list works, a 403 or 404 ends the program, because the permissions or the type are probably missing.
- `serve` stops on `SIGTERM` and hands over the lease before exiting.

## Testing

Tests run operators on a simulated clock: provide `kube.Server.Memory`, `std.tasks.Tasks.Deterministic` and
`std.tasks.SimClock`, as [`examples/site/operator_tests.blood`](../../examples/site/operator_tests.blood) does. Layers
with state must keep it in a `Channel`, because the simulator has no mutexes.

## Limits

- One worker per controller.
- No metrics or health endpoints.
- No shared cache: `reconcile` asks the server each time it reads another type.
