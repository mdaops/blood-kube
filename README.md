# blood-kube

[![ci](https://github.com/mdaops/blood-kube/actions/workflows/ci.yml/badge.svg)](https://github.com/mdaops/blood-kube/actions/workflows/ci.yml)

Kubernetes client and operator runtime for [Blood](https://github.com/anomalyco/blood) 0.0.19.

The API is shaped like Rust's [kube-rs](https://github.com/kube-rs/kube) (`Api<K>`, a `Resource` trait). The names
follow Go's [client-go](https://github.com/kubernetes/client-go), [controller-runtime](https://github.com/kubernetes-sigs/controller-runtime)
and the Kubernetes docs, so Go users can find their way around.

> **Status: pre-alpha.** Blood itself is pre-alpha. Expect breaking changes, and read [Limits](#limits) before running
> this against a cluster you care about.

## Packages

| Package | What it does | Go equivalent | kube-rs equivalent |
|---|---|---|---|
| [`kube`](kube/) | Typed client, every verb, watch, in-cluster sign-in, an in-memory fake API server, 29 generated kinds | `client-go` | `kube-client`, `kube-core` |
| [`kube.runtime`](kube/runtime/) | Controllers, work queue, finalizers, leader election, events, metrics, health checks, rate limits, admission webhooks, clean shutdown | `controller-runtime` | `kube-runtime` |
| [`kube-gen`](kube-gen/) | Writes Blood types from Kubernetes' OpenAPI description and from CRDs | code generators | `k8s-openapi`, `kopium` |
| [`kubeconfig`](kubeconfig/) | Connects the way `kubectl` does: client certificates, tokens, login commands | `clientcmd` | `kube::config` |
| [`openssl`](openssl/) | TLS from OpenSSL 3, for Blood's `http`. Not Kubernetes-specific | none | `openssl` |

## Installation

Install Blood 0.0.19, then add `kube` as a git dependency:

```sh
blood pkg add https://github.com/mdaops/blood-kube.git --path kube --branch main \
    --caps Clock,Fs,Net,Process,Random,Scheduler
```

The first run prints the capability grants that `kube`'s own dependencies need (`http`, `tls`, `schedule`). Add them to
your `workspace.blood`, as [this repo's](workspace.blood) does, and run it again. Use `--path kubeconfig` and
`--path openssl` the same way to connect with a kubeconfig. Those two need `--allow-ffi` and the system's `libssl` 3.

## Usage

### Api

```rust
let config_maps: kube.Api<kube.core.v1.ConfigMap> = kube.Api.namespaced("default")
let settings = config_maps.get("settings")?
let list = config_maps.list_all(std.Default.default())?
let applied = config_maps.apply(settings, kube.ApplyOptions { field_manager: "my-tool" })?
```

Your own types work too: derive `std.Json` and add two short `impl`s. Derive `kube.Schema` as well, and
[`kube.crd`](kube/#your-own-types) writes the CustomResourceDefinition. For types only known at run time,
`kube.Api.dynamic` keeps the raw JSON. See [`kube/`](kube/).

### Controller

```rust
let controller: kube.runtime.Controller<Site> = kube.runtime.Controller { api: sites, owns: [config_maps] }
kube.runtime.run(controller) { req, cache => try reconcile(req, cache) }?
```

See [`kube/runtime/`](kube/runtime/).

### Connecting

```rust
provide { std.sys.Host, http.DnsLookup, openssl.Sys } {
    let connection = kubeconfig.load(.None)?
    provide { kubeconfig.Server(connection) } {
        // use kube.Api here
    }
}
```

`kube.Config.in_cluster()` signs in with a pod's service account. `kubeconfig.find` tries both. See
[`kube/`](kube/#connecting) and [`kubeconfig/`](kubeconfig/).

## Examples

| Example | What it shows |
|---|---|
| [`examples/sync`](examples/sync/) | A useful operator: copies Secrets and ConfigMaps to other namespaces |
| [`examples/job-queue`](examples/job-queue/) | Holds thousands of Jobs back until there's room, with a proof that it never starts too many |
| [`examples/site`](examples/site/) | A small made-up `Site` operator that uses every runtime feature, running in a pod |
| [`examples/site-local`](examples/site-local/) | The same, run from your machine with your kubeconfig |

See [`examples/`](examples/).

## Development

```sh
blood pkg fetch                         # once, and after changing dependencies (blood pkg lock)
blood check
blood test --skip-tag slow              # BLOOD_NO_VERDICT_CACHE=1 forces a full run
blood test --release --tag slow         # a proof with a lot to go through
blood test --seeds 40 -k "copies end up"
```

Code that `needs { kube.Server }` runs unchanged on `kube.Server.Memory`, the in-memory fake. Operator tests run on a
simulated clock. The end-to-end scripts need a real API server. **They create and delete namespaces and cluster roles,
so check `kubectl config current-context` first and only use a throwaway cluster**, such as one from
`kind create cluster`:

```sh
sh examples/sync/e2e.sh
sh examples/site/e2e.sh
```

### What has been proved

Two copies of an operator never lead at once. [The proof](kube/runtime/leader_election_proof_tests.blood) goes through every
state that a model of the election can reach, over five million with three copies, however slow or broken the network is.
It found two bugs in the first version. It rests on assumptions, listed at the top of the file. The main ones are that
clocks run at the same speed and that work stops promptly once it's cancelled.

A [job queue](examples/job-queue/) never lets more run than its quota allows, even with old views, crashes and two
operators at once. [That proof](examples/job-queue/scheduler_proof_tests.blood) found a needless suspend.

### What has been tested

- Unit and operator tests, against the fake and on a simulated clock.
- Both `e2e.sh` scripts, against a kind cluster running Kubernetes 1.37, and earlier against a 1.38 API server with
  [kwok](https://kwok.sigs.k8s.io/) standing in for nodes.
- Both images, running as pods in kind.
- Mutation checks: bugs planted in the sync operator, the runtime and the fake were all caught.

Not yet tested: login commands against real EKS, GKE or AKS.

## Limits

- `kube.Server.Live` uses Blood's own TLS: unaudited pre-alpha code, TLS 1.3 only. `kubeconfig` uses OpenSSL instead.
- Admission webhooks are served with Blood's own TLS too.
- `kubeconfig` reuses connections. `kube.Server.Live` opens a new one for every call.

Each package's README lists its own limits.

## Roadmap

The parts of `client-go` and `controller-runtime` that operators use most are here. What could come next, if someone
needs it:

- Calls that share one HTTP/2 connection.
- Proxies and impersonation in kubeconfig.

`exec` and port-forward aren't planned: they are for tools like `kubectl` more than for operators.

## Licence

Licensed under the [Apache License, Version 2.0](LICENSE).
