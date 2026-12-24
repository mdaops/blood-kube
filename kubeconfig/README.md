# kubeconfig

Connects to a cluster the way `kubectl` does: with your kubeconfig, over OpenSSL. It plays the part of Go's
`clientcmd`, or `kube::config` in kube-rs.

```rust
provide { std.sys.Host, http.DnsLookup, openssl.Sys } {
    let connection = kubeconfig.load(.None)?    // or .Some("my-context")
    provide { kubeconfig.Server(connection) } {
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

## Connections

Calls share open connections, up to 8 idle ones. One is only used again if it's been idle for less than 45 seconds, the
server hasn't closed it, and the credentials are the same.

If a connection still fails as a call goes out, a read is sent again on a new one. A write fails with
`Error.Transport`, because it may have arrived.

## Requirements

It needs OpenSSL 3 (`libssl-dev` to build, `libssl` at run time). It depends on [`openssl`](../openssl/), so your
package must say `allow_ffi: true` for both:

```rust
Dep { name: "kubeconfig", source: .Git { ... }, caps: [...], allow_ffi: true }
Dep { name: "openssl", source: .Git { ... }, caps: [...], allow_ffi: true }
```

## Limits

- Login commands have only been tested with a stand-in script, not against real EKS, GKE or AKS.
- Watches each have a connection of their own. It speaks HTTP/1.1, so calls made at the same time need one each too.
