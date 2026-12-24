#!/bin/sh
# Checks the operator's admission and conversion webhooks, with the operator running in the cluster. Build its image and
# load it first, into a test cluster such as one from `kind create cluster`:
#
#     docker build -f examples/site/deploy/Dockerfile -t kube-demo . && kind load docker-image kube-demo
#     sh examples/site/webhooks-e2e.sh
#
# It needs `openssl` for a certificate. It works in the namespace `default`, and cleans up after itself.
set -eu
cd "$(dirname "$0")/../.."
dir=$(mktemp -d)
echo "Cluster: $(kubectl config current-context)"
cleanup() {
    code=$?
    [ "$code" = 0 ] || { echo "Operator logs:"; kubectl logs -l app=site-operator --prefix --tail=20 2>/dev/null || :; }
    kubectl delete mutatingwebhookconfiguration,validatingwebhookconfiguration site-operator --ignore-not-found >/dev/null 2>&1 || :
    kubectl apply -f examples/site/site-crd.json >/dev/null 2>&1 || :
    kubectl delete deployment,service site-operator --ignore-not-found >/dev/null 2>&1 || :
    for s in one two three old; do
        kubectl patch site $s --type=merge -p '{"metadata":{"finalizers":null}}' >/dev/null 2>&1 || :
        kubectl delete site $s --ignore-not-found --wait=false >/dev/null 2>&1 || :
    done
    kubectl delete secret site-operator-tls --ignore-not-found >/dev/null 2>&1 || :
    kubectl delete -f examples/site/deploy/rbac.yaml --ignore-not-found >/dev/null 2>&1 || :
    rm -rf "$dir"
}
trap cleanup EXIT
fail() { echo "FAIL  $1"; exit 1; }

# A certificate for the Service, from an authority of its own.
certificate() {
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 -subj "/CN=$1" -keyout "$dir/ca.key" -out "$dir/ca.crt" 2>/dev/null
    openssl req -newkey "$2" $3 -nodes -subj /CN=site-operator -keyout "$dir/tls.key" -out "$dir/tls.csr" 2>/dev/null
    printf 'subjectAltName=DNS:site-operator.default.svc\nextendedKeyUsage=serverAuth\n' >"$dir/ext"
    openssl x509 -req -in "$dir/tls.csr" -CA "$dir/ca.crt" -CAkey "$dir/ca.key" -CAcreateserial -days 2 -extfile "$dir/ext" -out "$dir/tls.crt" 2>/dev/null
    [ -n "${4:-}" ] || secret
}
secret() {
    kubectl create secret tls site-operator-tls --cert="$dir/tls.crt" --key="$dir/tls.key" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
}
site() { printf 'apiVersion: example.com/v1\nkind: Site\nmetadata: {name: %s, namespace: default}\nspec: {host: %s, replicas: 0}\n' "$1" "$2"; }

# The API server also needs to know who signed the certificate when it asks for a conversion.
trust() {
    ca=$(base64 <"$dir/ca.crt" | tr -d '\n')
    kubectl patch crd sites.example.com --type=json -p "[{\"op\":\"add\",\"path\":\"/spec/conversion/webhook/clientConfig/caBundle\",\"value\":\"$ca\"}]" >/dev/null
}

certificate first ec "-pkeyopt ec_paramgen_curve:P-256"
kubectl apply -f examples/site/deploy/site-crd-versions.json -f examples/site/deploy/rbac.yaml >/dev/null
kubectl wait --for=condition=Established crd/sites.example.com --timeout=30s >/dev/null
trust
sed "s/CA_BUNDLE/$(base64 <"$dir/ca.crt" | tr -d '\n')/" examples/site/deploy/webhooks.yaml | kubectl apply -f - >/dev/null
kubectl rollout status deployment/site-operator --timeout=90s >/dev/null
echo "ok    both copies answer"

# The Service takes a moment to find its pods.
i=0
until site one Shop.Example | kubectl apply -f - >/dev/null 2>"$dir/why"; do i=$((i + 1)); [ $i -lt 20 ] || fail "$(cat "$dir/why")"; sleep 0.5; done
echo "ok    the API server reaches them (after $i tries)"
[ "$(kubectl get site one -o 'jsonpath={.spec.host}')" = shop.example ] || fail "the host isn't in lowercase"
echo "ok    a host is changed to lowercase"
if out=$(site two SHOP.example | kubectl apply -f - 2>&1); then fail "two sites have the same host"; fi
case $out in *"the site one already answers to shop.example"*) ;; *) fail "it doesn't say why: $out" ;; esac
echo "ok    a host that's taken is refused, and kubectl says why"
site two other.example | kubectl apply -f - >/dev/null
echo "ok    another host is fine"
[ "$(kubectl get sites.v1alpha1.example.com two -o 'jsonpath={.apiVersion} {.spec.domain}')" = "example.com/v1alpha1 other.example" ] || fail "it can't be read as the old version"
printf 'apiVersion: example.com/v1alpha1\nkind: Site\nmetadata: {name: old, namespace: default}\nspec: {domain: OLD.example, replicas: 0}\n' | kubectl apply -f - >/dev/null
[ "$(kubectl get sites.v1.example.com old -o 'jsonpath={.spec.host}')" = old.example ] || fail "the old version isn't converted, or misses the other webhooks"
[ "$(kubectl get sites.v1alpha1.example.com -o name | wc -l)" = 3 ] || fail "it can't list them as the old version"
echo "ok    the old version can still be read, written and listed"
i=0
while [ $i -lt 40 ]; do i=$((i + 1)); kubectl patch site two --type=merge -p "{\"spec\":{\"replicas\":$((i % 2))}}" >/dev/null || fail "a change was refused"; done
echo "ok    40 changes in a row, over both copies"

# An RSA key this time, as cert-manager makes by default. While the pods change over, both authorities are
# trusted. The pods see a changed Secret within a minute or two.
cp "$dir/ca.crt" "$dir/first.crt"
certificate second rsa:2048 "" later
cat "$dir/first.crt" >>"$dir/ca.crt"
trust
for c in mutating validating; do
    kubectl patch ${c}webhookconfiguration site-operator --type=json -p "[{\"op\":\"replace\",\"path\":\"/webhooks/0/clientConfig/caBundle\",\"value\":\"$(base64 <"$dir/ca.crt" | tr -d '\n')\"}]" >/dev/null
done
sleep 2
secret
# Something is always being saved meanwhile, and nothing may be refused.
i=0
until [ "$(kubectl logs -l app=site-operator --tail=-1 | grep -c "certificate has changed")" -ge 2 ]; do
    i=$((i + 1)); [ $i -lt 2000 ] || fail "it never took the new certificate"
    kubectl patch site two --type=merge -p "{\"spec\":{\"replicas\":$((i % 2))}}" >/dev/null || fail "a change was refused while the certificate changed"
done
j=0
while [ $j -lt 60 ]; do j=$((j + 1)); kubectl patch site two --type=merge -p "{\"spec\":{\"replicas\":$((j % 2))}}" >/dev/null || fail "a change was refused after the certificate changed"; done
echo "ok    $((i + j)) changes went through while the certificate changed"
sleep 1
i=0
while [ $i -lt 10 ]; do i=$((i + 1)); site three Third.Example | kubectl apply -f - >/dev/null || fail "refused with the new certificate"; kubectl patch site three --type=merge -p '{"spec":{"host":"X.example"}}' >/dev/null; done
[ "$(kubectl get pods -l app=site-operator -o 'jsonpath={.items[*].status.containerStatuses[0].restartCount}')" = "0 0" ] || fail "a pod restarted"
kubectl get sites.v1alpha1.example.com one >/dev/null || fail "conversions fail with the new certificate"
echo "ok    a new certificate is used without a restart"
echo "All good."
