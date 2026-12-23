# kubeconfig

Connects to a cluster the way `kubectl` does: with your kubeconfig, over OpenSSL. It plays the part of Go's
`clientcmd`, or `kube::config` in kube-rs.

```rust
provide { std.sys.Host, http.DnsLookup, openssl.Sys } {
    let c = kubeconfig.load(.None)?         // or .Some("my-context")
    provide { kubeconfig.Server(c) } {
        // use kube.Api here
    }
}
```

`kubeconfig.find` also works inside a pod, using its service account, so the same binary runs in both places.
[`examples/sync`](../examples/sync/) uses it.

## Supported

- Client certificates and keys, inline or as files.
- Bearer tokens, inline or as files.
- Login commands (`exec`), as used by EKS, GKE and AKS.
- Choosing a context and namespace.

It refuses what it can't honour: proxies, impersonation and keys with a passphrase.

## Requirements

It needs OpenSSL 3 (`libssl-dev` to build, `libssl` at run time). It depends on [`openssl`](../openssl/), so your
package must say `allow_ffi: true` for both:

```rust
Dep { name: "kubeconfig", source: .Git { ... }, caps: [...], allow_ffi: true }
Dep { name: "openssl", source: .Git { ... }, caps: [...], allow_ffi: true }
```

## Limits

- Login commands have only been tested with a stand-in script, not against real EKS, GKE or AKS.
- It hasn't had mutation checks (planted bugs) like the rest of the repo.
