# job-queue

An operator that holds Jobs back until there's room for them. It's a small version of what
[Kueue](https://kueue.sigs.k8s.io) does, with Kueue's names, and it's here to put the runtime under pressure.

```yaml
apiVersion: queue.example.com/v1
kind: ClusterQueue
metadata: {name: gpu}
spec:
  nominalQuota: {cpu: 16, nvidia.com/gpu: 2}
---
apiVersion: batch/v1
kind: Job
metadata:
  name: train
  labels:
    queue.example.com/queue-name: gpu
    queue.example.com/priority: "10"     # optional: higher goes first, then older
spec: ...                                # any ordinary Job
```

A webhook suspends the new Job, and the operator starts it once everything it requests fits. The rest is up to
Kubernetes' own Job controller.

- A Job that requests something the queue has no quota for never starts, and you get a warning when you create it.
- By default, smaller Jobs may overtake one that doesn't fit yet, so a large one can wait for a long time.
  `queueingStrategy: StrictFIFO` makes them wait behind it.
- A running Job is never stopped for a more urgent one, nor when the quota is lowered.
- One that's started by hand is suspended again. For a moment, more can run than the quota allows.
- Only requests count, not what's really used. The pods of a deleted Job can take a while to go, and don't count.

## Never more than the quota

The Jobs that seem to be running can't be what counts, because what the operator sees is always a little old. So it
keeps a list of reservations in the queue's status:

1. It works out who gets the free room, and saves the reservations. The API server refuses that if the queue has changed
   since it was read, and then the operator starts again.
2. Only then does it start the Jobs.

It can crash anywhere in between, or have a second copy that also thinks it leads.
[`scheduler_proof_tests.blood`](scheduler_proof_tests.blood) proves it, with either three Jobs and one operator or two of
each, by going through every state a model can reach. The model uses the real [`reserve`](scheduler.blood).

The first design was wrong, and a test with a random schedule found out. The queue and the Jobs are watched separately,
so an operator can see a reservation for a Job before it sees the Job. It took the Job for deleted, and gave its room
away. Now it asks the server before it does that.

## Trying it

```sh
docker build -f examples/job-queue/deploy/Dockerfile -t job-queue . && kind load docker-image job-queue
sh examples/job-queue/e2e.sh             # needs a test cluster with real nodes
sh examples/job-queue/scale.sh 5000      # needs one with pretend nodes: see the script
```

On one machine, over ten queues of 50 CPUs, with Jobs of one CPU that end at once on kwok's pretend nodes:

| | 5,000 Jobs | 20,000 Jobs |
|---|---|---|
| Until all have finished | 98 s | 405 s |
| Without any queue | 101 s | not measured |
| Queues over their quota | none | none |
| Processor time | 5 s | 58 s |
| Memory | 104 MB | 332 MB |

The 5,000 were measured before the operator had `debounce_ms`, which only makes less work. So the cluster is what takes
the time, and not the operator. `deploy/operator.yaml` gives it 256 MB: raise that for more
than about 10,000 Jobs. Finished ones count until they're deleted, so set `ttlSecondsAfterFinished`.
