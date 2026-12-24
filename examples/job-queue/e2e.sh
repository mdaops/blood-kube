#!/bin/sh
# Checks the operator in a cluster whose nodes really run containers. Build its image and load it first,
# into a test cluster such as one from `kind create cluster`:
#
#     docker build -f examples/job-queue/deploy/Dockerfile -t job-queue . && kind load docker-image job-queue
#     sh examples/job-queue/e2e.sh
#
# It needs `openssl` for a certificate. It makes the namespaces job-queue and job-queue-e2e, a CRD, webhooks
# and cluster-wide permissions, and deletes them.
set -eu
cd "$(dirname "$0")/../.."
dir=$(mktemp -d)
ns=job-queue-e2e
echo "Cluster: $(kubectl config current-context)"
cleanup() {
    code=$?
    [ "$code" = 0 ] || { echo "Operator logs:"; kubectl -n job-queue logs -l app=job-queue --prefix --tail=20 2>/dev/null || :; }
    kubectl delete mutatingwebhookconfiguration,validatingwebhookconfiguration job-queue --ignore-not-found >/dev/null 2>&1 || :
    kubectl delete namespace $ns job-queue --ignore-not-found --wait=false >/dev/null 2>&1 || :
    kubectl delete clusterrole,clusterrolebinding job-queue --ignore-not-found >/dev/null 2>&1 || :
    kubectl delete crd clusterqueues.queue.example.com --ignore-not-found >/dev/null 2>&1 || :
    rm -rf "$dir"
}
trap cleanup EXIT
fail() { echo "FAIL  $1"; exit 1; }
# eventually WHAT WANT COMMAND...: waits up to 60 seconds for the command to print WANT.
eventually() {
    what=$1; want=$2; shift 2
    i=0
    while [ $i -lt 300 ]; do
        got=$("$@" 2>/dev/null || :)
        if [ "$got" = "$want" ]; then echo "ok    $what"; return 0; fi
        i=$((i + 1)); sleep 0.2
    done
    fail "$what: wanted '$want', got '$got'"
}
k() { kubectl -n $ns "$@"; }
# job NAME CPU SECONDS [PRIORITY]
job() {
    cat <<Y
apiVersion: batch/v1
kind: Job
metadata:
  name: $1
  labels: {queue.example.com/queue-name: small, queue.example.com/priority: "${4:-0}"}
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      terminationGracePeriodSeconds: 0
      containers: [{name: main, image: "busybox:1.37", command: [sleep, "$3"], resources: {requests: {cpu: "$2"}}}]
---
Y
}
# The Jobs that aren't suspended or finished, in order.
running() { k get jobs -o go-template='{{range .items}}{{if and (not .spec.suspend) (not .status.completionTime)}}{{.metadata.name}} {{end}}{{end}}' | sed 's/ $//'; }

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 2 -subj /CN=job-queue-e2e -keyout "$dir/ca.key" -out "$dir/ca.crt" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -subj /CN=job-queue -keyout "$dir/tls.key" -out "$dir/tls.csr" 2>/dev/null
printf 'subjectAltName=DNS:job-queue.job-queue.svc\nextendedKeyUsage=serverAuth\n' >"$dir/ext"
openssl x509 -req -in "$dir/tls.csr" -CA "$dir/ca.crt" -CAkey "$dir/ca.key" -CAcreateserial -days 2 -extfile "$dir/ext" -out "$dir/tls.crt" 2>/dev/null
kubectl apply -f examples/job-queue/deploy/crd.json >/dev/null
kubectl wait --for=condition=Established crd/clusterqueues.queue.example.com --timeout=30s >/dev/null
kubectl create namespace job-queue >/dev/null
kubectl -n job-queue create secret tls job-queue-tls --cert="$dir/tls.crt" --key="$dir/tls.key" >/dev/null
sed "s/CA_BUNDLE/$(base64 <"$dir/ca.crt" | tr -d '\n')/" examples/job-queue/deploy/operator.yaml | kubectl apply -f - >/dev/null 2>&1
kubectl create namespace $ns >/dev/null
kubectl -n job-queue rollout status deployment/job-queue --timeout=90s >/dev/null
printf 'apiVersion: queue.example.com/v1\nkind: ClusterQueue\nmetadata: {name: small}\nspec: {nominalQuota: {cpu: 200m}}\n' | kubectl apply -f - >/dev/null

# The Service takes a moment to find its pods.
i=0
until job a 100m 3600 | k apply -f - >/dev/null 2>"$dir/why"; do i=$((i + 1)); [ $i -lt 20 ] || fail "$(cat "$dir/why")"; sleep 0.5; done
{ job b 100m 3600; job c 100m 3600; job large 200m 3600; } | k apply -f - >/dev/null
eventually "two Jobs fit" "a b" running
eventually "and their pods run" 2 sh -c "kubectl -n $ns get pods --field-selector=status.phase=Running -o name | wc -l"
eventually "kubectl shows the queue" "small BestEffortFIFO 2 2" sh -c "kubectl get cq small --no-headers | awk '{print \$1, \$2, \$3, \$4}'"
job urgent 100m 5 9 | k apply -f - >/dev/null
k delete job a >/dev/null
eventually "the urgent one goes first" "b urgent" running
eventually "and the next when it's done" "b c" running
k patch job large --type=merge -p '{"spec":{"suspend":false}}' >/dev/null
eventually "one that's started by hand is paused" "b c" running
case $(job huge 1 1 | k apply -f - 2>&1) in *"will never start"*) echo "ok    a Job that's too large gets a warning" ;; *) fail "no warning" ;; esac
if k label job b queue.example.com/queue-name=other --overwrite >/dev/null 2>&1; then fail "a running Job changed its queue"; fi
echo "ok    a running Job can't change its queue"

# b and c run, and are as important as each other. c is the newer one.
kubectl patch clusterqueue small --type=merge -p '{"spec":{"preemption":{"withinClusterQueue":"LowerPriority"}}}' >/dev/null
k delete job large huge >/dev/null
job important 100m 8 9 | k apply -f - >/dev/null
eventually "a more important one takes the place of another" "b important" running
eventually "whose pods have gone" "" k get pods -l batch.kubernetes.io/job-name=c -o name
eventually "and which says why" Preempted k get events --field-selector involvedObject.name=c,reason=Preempted -o 'jsonpath={.items[*].reason}'
eventually "it runs again afterwards" "b c" running
if k annotate job b queue.example.com/evictions=5 --overwrite >/dev/null 2>&1; then fail "someone else changed the count of evictions"; fi
echo "ok    nobody else can change the count of evictions"

# Both copies are killed without warning while Jobs come and go.
kubectl patch clusterqueue small --type=merge -p '{"spec":{"nominalQuota":{"cpu":"300m"}}}' >/dev/null
k delete job b c >/dev/null
i=0
while [ $i -lt 12 ]; do i=$((i + 1)); job "n$i" 100m 4 $((i / 5)); done | k apply -f - >/dev/null
over=0
i=0
while [ $i -lt 150 ]; do
    i=$((i + 1))
    [ $i != 15 ] || kubectl -n job-queue delete pods -l app=job-queue --grace-period=0 --force >/dev/null 2>&1
    [ "$(running | wc -w)" -le 3 ] || over=$((over + 1))
    [ "$(k get jobs -o go-template='{{range .items}}{{if .status.completionTime}}x{{end}}{{end}}')" != xxxxxxxxxxxxxx ] || break
    sleep 0.3
done
[ $over = 0 ] || fail "more than three ran at once, $over times"
eventually "12 more finish, though the operator was killed" 14 sh -c "kubectl -n $ns get jobs -o go-template='{{range .items}}{{if .status.completionTime}}x{{\"\\n\"}}{{end}}{{end}}' | wc -l"
echo "ok    and never more than three at once"
if kubectl -n job-queue logs -l app=job-queue --tail=-1 | grep -i forbidden; then fail "it lacks a permission"; fi
echo "All good."
