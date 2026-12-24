#!/bin/sh
# Times many Jobs over ten queues, and looks for queues that go over their quota. Use a cluster whose nodes
# only pretend to run things, such as one from kwok:
#
#     kwokctl create cluster --extra-args kube-controller-manager=kube-api-qps=1000 \
#         --extra-args kube-controller-manager=kube-api-burst=2000
#     kwokctl scale node --replicas 20
#     sh examples/job-queue/scale.sh 5000
#
# The operator runs on this machine, with your kubeconfig and without its webhooks. It makes the namespace
# job-queue-scale, ten queues and a CRD, and deletes them.
set -eu
cd "$(dirname "$0")/../.."
total=${1:-5000}
dir=$(mktemp -d)
ns=job-queue-scale
echo "Cluster: $(kubectl config current-context)"
cleanup() {
    [ -z "${op:-}" ] || kill "$op" 2>/dev/null || :
    kubectl delete crd clusterqueues.queue.example.com --ignore-not-found >/dev/null 2>&1 || :
    kubectl delete namespace $ns --ignore-not-found --wait=false >/dev/null 2>&1 || :
    rm -rf "$dir"
}
trap cleanup EXIT
metric() { curl -fsS http://127.0.0.1:18080/metrics | grep "^$1" | awk '{ sum += $2 } END { print sum + 0 }'; }

blood build --release job_queue.main -o "$dir/job-queue" >/dev/null
kubectl apply -f examples/job-queue/deploy/crd.json >/dev/null
kubectl wait --for=condition=Established crd/clusterqueues.queue.example.com --timeout=30s >/dev/null
kubectl create namespace $ns >/dev/null
q=0
while [ $q -lt 10 ]; do
    printf -- '---\napiVersion: queue.example.com/v1\nkind: ClusterQueue\nmetadata: {name: scale-%s}\nspec: {nominalQuota: {cpu: 50}}\n' $q
    q=$((q + 1))
done | kubectl apply -f - >/dev/null
i=0
while [ $i -lt "$total" ]; do
    echo "{\"apiVersion\":\"batch/v1\",\"kind\":\"Job\",\"metadata\":{\"name\":\"j$i\",\"namespace\":\"$ns\",\"labels\":{\"queue.example.com/queue-name\":\"scale-$((i % 10))\",\"queue.example.com/priority\":\"$((i % 3))\"}},\"spec\":{\"suspend\":true,\"template\":{\"spec\":{\"restartPolicy\":\"Never\",\"tolerations\":[{\"operator\":\"Exists\"}],\"containers\":[{\"name\":\"main\",\"image\":\"busybox\",\"resources\":{\"requests\":{\"cpu\":\"1\"}}}]}}}}"
    i=$((i + 1))
done >"$dir/jobs.json"
split -n l/8 "$dir/jobs.json" "$dir/part-"
began=$(date +%s)
for part in "$dir"/part-*; do kubectl create -f "$part" >/dev/null & done
wait
echo "$total Jobs created in $(($(date +%s) - began)) s"

began=$(date +%s)
"$dir/job-queue" --namespace $ns --port 18080 2>"$dir/log" & op=$!
over=0
looks=0
while :; do
    kubectl get cq -o go-template='{{range .items}}{{with .status}}{{.pendingWorkloads}} {{.admittedWorkloads}}{{else}}1 0{{end}}{{"\n"}}{{end}}' >"$dir/now"
    looks=$((looks + 1))
    over=$((over + $(awk '$2 > 50' "$dir/now" | wc -l)))
    [ "$(awk '{ left += $1 + $2 } END { print left }' "$dir/now")" != 0 ] || break
    [ $(($(date +%s) - began)) -lt 1500 ] || { echo "FAIL  not done in 25 minutes"; cat "$dir/now"; tail -5 "$dir/log"; exit 1; }
    sleep 1
done
took=$(($(date +%s) - began))
echo "all finished in $took s, $((total / (took + 1))) a second"
echo "queues over their quota: $over, in $looks looks"
echo "reconciles: $(metric 'controller_runtime_reconcile_total'), of which failed: $(metric 'controller_runtime_reconcile_errors_total')"
echo "seconds spent reconciling: $(metric 'controller_runtime_reconcile_time_seconds_sum')"
echo "calls to the server: $(metric 'rest_client_requests_total')"
echo "memory: $(awk '/VmHWM/ { print int($2 / 1024) }' /proc/$op/status) MB at most, processor: $(ps -o time= -p $op)"
grep -c warn "$dir/log" | sed 's/^/warnings: /'
[ $over = 0 ]
