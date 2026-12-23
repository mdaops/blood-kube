#!/bin/sh
# Runs two copies of the operator on this machine against whatever cluster `kubectl` points at, with
# only the permissions in deploy/operator.yaml, and checks that they do their job. Use a test
# cluster, such as one from `kind create cluster`. It needs `curl`, and OpenSSL 3's development files to build.
# It makes namespaces that start with `sync-e2e-` and some cluster-wide permissions, and deletes them.
#
#     sh examples/sync/e2e.sh
set -eu
cd "$(dirname "$0")/../.."
dir=$(mktemp -d)
echo "Cluster: $(kubectl config current-context)"

cleanup() {
    code=$?
    for p in ${one:-} ${two:-}; do kill "$p" 2>/dev/null || :; done
    [ "$code" = 0 ] || { echo "Operator logs:"; tail -n 20 "$dir"/*.log 2>/dev/null || :; }
    kubectl delete namespace sync-e2e-home sync-e2e-a sync-e2e-b sync-e2e-c sync-e2e-other sync-operator --ignore-not-found --wait=false >/dev/null 2>&1 || :
    kubectl delete clusterrole,clusterrolebinding sync-operator --ignore-not-found >/dev/null 2>&1 || :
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
get() { kubectl -n "sync-e2e-$1" get "$2" -o "jsonpath=$3" --ignore-not-found; }
# Where there's a copy of this, in order.
where() { kubectl get "$1" -A -l sync.example.com/copy-of -o "jsonpath={range .items[?(@.metadata.name=='$2')]}{.metadata.namespace} {end}" | sed 's/sync-e2e-//g; s/ $//'; }
leader() { kubectl -n sync-operator get lease sync-operator -o 'jsonpath={.spec.holderIdentity}'; }

blood build sync_operator.main -o "$dir/sync-operator" >/dev/null
kubectl apply -f examples/sync/deploy/operator.yaml >/dev/null
# The image isn't there, and we run it here instead.
kubectl -n sync-operator delete deployment sync-operator >/dev/null
for ns in home a b other; do kubectl create namespace sync-e2e-$ns >/dev/null; done

# A kubeconfig with the service account's own token, so missing permissions show up here.
kubectl config view --raw --minify --flatten >"$dir/config"
token=$(kubectl -n sync-operator create token sync-operator --duration=1h)
KUBECONFIG=$dir/config kubectl config set-credentials sync --token="$token" >/dev/null
KUBECONFIG=$dir/config kubectl config set-context --current --user=sync --namespace=sync-operator >/dev/null
start() { KUBECONFIG=$dir/config HOSTNAME=$1 "$dir/sync-operator" --sources sync-e2e-home --port "$2" 2>"$dir/$1.log" & }
page() { curl -fsS "http://127.0.0.1:$1/$2"; }
metric() { page "$1" metrics | grep -F "$2" | sed 's/.* //'; }

start one 18081; one=$!
eventually "the first copy leads" one sh -c 'kubectl -n sync-operator get lease sync-operator -o "jsonpath={.spec.holderIdentity}" | cut -d- -f1'
start two 18082; two=$!
eventually "both copies are healthy" okok sh -c 'curl -fsS http://127.0.0.1:18081/readyz http://127.0.0.1:18082/healthz'
eventually "one says it leads" 1 metric 18081 'leader_election_master_status{'
eventually "and the other that it doesn't" 0 metric 18082 'leader_election_master_status{'

kubectl apply -f - >/dev/null <<Y
apiVersion: v1
kind: Secret
metadata:
  name: pull
  namespace: sync-e2e-home
  labels: {sync.example.com/share: "true"}
  annotations: {sync.example.com/to: "sync-e2e-*"}
type: kubernetes.io/dockerconfigjson
stringData: {.dockerconfigjson: '{"auths":{}}'}
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: settings
  namespace: sync-e2e-home
  labels: {sync.example.com/share: "true"}
  annotations: {sync.example.com/to: "sync-e2e-a, sync-e2e-c"}
data: {colour: red}
---
apiVersion: v1
kind: ConfigMap
metadata: {name: settings, namespace: sync-e2e-other}
data: {colour: theirs}
Y
eventually "a Secret reaches every matching namespace" "a b other" where secrets pull
eventually "with its type" kubernetes.io/dockerconfigjson get a secret/pull '{.type}'
eventually "a ConfigMap reaches only the one listed" a where configmaps settings
kubectl -n sync-e2e-home patch configmap settings -p '{"data":{"colour":"blue"}}' >/dev/null
eventually "a change is copied" blue get a configmap/settings '{.data.colour}'
kubectl create namespace sync-e2e-c >/dev/null
eventually "a new namespace gets its copy" blue get c configmap/settings '{.data.colour}'
kubectl -n sync-e2e-a patch configmap settings -p '{"data":{"colour":"meddled"}}' >/dev/null
eventually "a changed copy is put back" blue get a configmap/settings '{.data.colour}'
kubectl -n sync-e2e-a delete configmap settings >/dev/null
eventually "a deleted copy is replaced" blue get a configmap/settings '{.data.colour}'
kubectl -n sync-e2e-a patch configmap settings -p '{"immutable":true}' >/dev/null
kubectl -n sync-e2e-home patch configmap settings -p '{"data":{"colour":"green"}}' >/dev/null
eventually "a copy that was made immutable is replaced" green get a configmap/settings '{.data.colour}'

kubectl -n sync-e2e-home annotate configmap settings --overwrite sync.example.com/to='sync-e2e-*' >/dev/null
eventually "someone else's object gets a warning" NameTaken sh -c 'kubectl -n sync-e2e-home get events -o "jsonpath={.items[*].reason}"'
eventually "and is left alone" theirs get other configmap/settings '{.data.colour}'

kubectl delete namespace sync-e2e-b --timeout=60s >/dev/null
eventually "a namespace can be deleted" "a c other" where secrets pull

[ "$(metric 18081 'controller_runtime_reconcile_total{controller="configmap",result="success"}')" -gt 0 ] && echo "ok    it counts its work"
kill $one; wait $one; one=
began=$(date +%s)
eventually "the second copy takes over" two sh -c 'kubectl -n sync-operator get lease sync-operator -o "jsonpath={.spec.holderIdentity}" | cut -d- -f1'
took=$(($(date +%s) - began))
[ $took -le 5 ] && echo "ok    within $took s" || { echo "FAIL  it took $took s"; exit 1; }
kill $two; wait $two; two=
# Deleted and unshared while nothing is running.
kubectl -n sync-e2e-home delete secret pull >/dev/null
kubectl -n sync-e2e-home label configmap settings sync.example.com/share- >/dev/null
start three 18081; one=$!
eventually "what went while it was down is cleaned up" "" where secrets pull
eventually "and so is what stopped being shared" "" where configmaps settings
eventually "but not the original" green get home configmap/settings '{.data.colour}'
eventually "or someone else's" theirs get other configmap/settings '{.data.colour}'
if grep -i forbidden "$dir"/*.log | grep -v 'being terminated'; then echo "FAIL  it lacks a permission"; exit 1; fi
echo "ok    with only its own permissions"
kill $one; wait $one; one=
echo "All good."
