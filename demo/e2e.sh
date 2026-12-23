#!/bin/sh
# Runs the operator on this machine against whatever cluster `kubectl` points at, and checks that
# it does its job. Use a test cluster, such as one from `kwokctl create cluster` or
# `kind create cluster`. Everything happens in the namespace kube-demo-e2e, which it deletes.
#
#     sh demo/e2e.sh
set -eu
cd "$(dirname "$0")/.."
ns=kube-demo-e2e
port=${PORT:-18081}
dir=$(mktemp -d)
echo "Cluster: $(kubectl config current-context)"

cleanup() {
    code=$?
    [ -z "${op:-}" ] || kill "$op" 2>/dev/null || :
    [ -z "${proxy:-}" ] || kill "$proxy" 2>/dev/null || :
    [ "$code" = 0 ] || { echo "Operator log:"; tail -20 "$dir/operator.log" 2>/dev/null || :; }
    # The operator is gone, so let go of anything still waiting for it.
    for s in $(kubectl -n $ns get sites -o name 2>/dev/null); do
        kubectl -n $ns patch "$s" --type=merge -p '{"metadata":{"finalizers":null}}' >/dev/null 2>&1 || :
    done
    kubectl delete namespace $ns --ignore-not-found --wait=false >/dev/null 2>&1 || :
    rm -rf "$dir"
}
trap cleanup EXIT

# eventually WHAT WANT COMMAND...: waits up to 60 seconds for the command to print WANT.
eventually() {
    what=$1; want=$2; shift 2
    i=0
    while [ $i -lt 300 ]; do
        got=$("$@" 2>/dev/null || :)
        if [ "$got" = "$want" ]; then echo "ok    $what"; return 0; fi
        i=$((i + 1)); sleep 0.2
    done
    echo "FAIL  $what: wanted '$want', got '$got'"
    return 1
}
k() { kubectl -n $ns "$@"; }
ready() { k get site shop -o 'jsonpath={.status.ready}'; }
available() { k get deployment shop -o 'jsonpath={.status.availableReplicas}'; }
hosts() { k get pods -l site=shop --field-selector=status.phase=Running -o 'jsonpath={range .items[*]}{.spec.containers[0].env[0].value}{"\n"}{end}' | sort -u; }
left() { k get deployments,pods,configmaps -o name | grep -cE '/shop' || :; }

blood build demo.main -o "$dir/demo" >/dev/null
kubectl apply -f demo/site-crd.yaml >/dev/null
kubectl wait --for=condition=Established crd/sites.example.com --timeout=30s >/dev/null
kubectl create namespace $ns >/dev/null
kubectl proxy --port="$port" >/dev/null & proxy=$!
sleep 1
DEMO_OPERATOR=e2e "$dir/demo" "http://127.0.0.1:$port" $ns 2>"$dir/operator.log" & op=$!

k apply -f - >/dev/null <<Y
apiVersion: example.com/v1
kind: Site
metadata: {name: shop}
spec: {host: shop.example, replicas: 3}
Y
eventually "a new Site becomes ready" true ready
eventually "with 3 pods" 3 available
k patch site shop --type=merge -p '{"spec":{"replicas":5}}' >/dev/null
eventually "scales to 5" 5 available
k patch site shop --type=merge -p '{"spec":{"host":"new.example"}}' >/dev/null
eventually "rolls every pod over to a new host" new.example hosts
k delete deployment shop >/dev/null
eventually "replaces a deleted Deployment" 5 available
k scale deployment shop --replicas=1 >/dev/null
eventually "undoes a manual change" 5 k get deployment shop -o 'jsonpath={.spec.replicas}'
eventually "and is ready again" true ready
k delete site shop --timeout=60s >/dev/null
eventually "cleans everything up" 0 left
echo "All good."
