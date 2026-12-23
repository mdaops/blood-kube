#!/bin/sh
# Checks scaling, eviction, restarts and logs against whatever cluster `kubectl` points at. It needs
# nodes that really run containers, so use a test cluster such as one from `kind create cluster`,
# not kwok. Everything happens in the namespace kube-pods-e2e, which it deletes.
#
#     sh examples/site-local/pods-e2e.sh
set -eu
cd "$(dirname "$0")/../.."
ns=kube-pods-e2e
dir=$(mktemp -d)
echo "Cluster: $(kubectl config current-context)"
cleanup() { kubectl delete namespace $ns --ignore-not-found --wait=false >/dev/null 2>&1 || :; rm -rf "$dir"; }
trap cleanup EXIT
blood build demo_local.main -o "$dir/demo" >/dev/null
kubectl create namespace $ns >/dev/null
k() { kubectl -n $ns "$@"; }
k create deployment talk --image=busybox:1.37 -- sh -c 'trap exit TERM; while :; do echo tick; sleep 1; done' >/dev/null
k rollout status deployment/talk --timeout=120s >/dev/null
sleep 2
got=$("$dir/demo" pods --namespace $ns)
want='copies: 1
last line: tick
followed: 3, stopped
evicted: true
asked for: 2'
[ "$got" = "$want" ] || { echo "FAIL  wanted:"; echo "$want"; echo "got:"; echo "$got"; exit 1; }
echo "ok    scale, logs, follow and evict"
k rollout status deployment/talk --timeout=120s >/dev/null
[ "$(k get deployment talk -o 'jsonpath={.status.readyReplicas}')" = 2 ] && echo "ok    two copies are up"
[ -n "$(k get deployment talk -o 'jsonpath={.spec.template.metadata.annotations.kubectl\.kubernetes\.io/restartedAt}')" ] && echo "ok    after a restart"
echo "All good."
