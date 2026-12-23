# openssl

TLS from OpenSSL 3 for Blood's `http` package. It knows nothing about Kubernetes. It lives here because
[`kubeconfig`](../kubeconfig/) is its only user so far, and it will move to a repo of its own once something else needs
it.

It is a thin binding to `libssl` and `libcrypto`. The C functions it may call are listed in
[`package.blood`](package.blood).

## Requirements

- OpenSSL 3: `libssl-dev` to build, `libssl` at run time.
- It runs C code with all of your program's privileges, so a package that uses it needs `allow_ffi: true`.

## Limits

- Client side only.
- It hasn't had mutation checks (planted bugs) like the rest of the repo.
