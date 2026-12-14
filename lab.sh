set -euo pipefail
trap 'jobs -pr | xargs -r kill || true' EXIT
for app in prometheus grafana; do kubectl -n monitoring16 rollout status deployment/$app --timeout=250s; done
kubectl -n monitoring16 port-forward svc/grafana 3300:3000 >/tmp/grafana.log &
kubectl -n monitoring16 port-forward svc/prometheus 9096:9090 >/tmp/prom.log &
sleep 4
stage=$1
if [[ $stage == before ]]; then python setup.py; else first=$(cat proof/sha-before.txt); fi
kubectl -n argocd port-forward svc/argocd-server 8443:443 >/tmp/argo.log &
for stage in "$1"; do
  for i in {1..120}; do
    sha=$(git ls-remote https://github.com/DaryaKlyukvina/devops-gitops-exam.git refs/heads/main | cut -f1)
    status=$(kubectl -n argocd get app exam-web -o jsonpath='{.status.sync.status} {.status.health.status} {.status.sync.revision}')
    echo "$stage $status"
    if [[ "$status" == "Synced Healthy $sha" ]] && [[ "$stage" == before || "$sha" != "$first" ]]; then break; fi
    sleep 6
  done
  [[ "$status" == "Synced Healthy $sha" ]]
  if [[ "$stage" == before ]]; then first=$sha; else test "$sha" != "$first"; fi
  echo "$sha" > proof/sha-$stage.txt
  kubectl -n devops16 rollout status deploy/demo-web
  {
    echo "Git SHA: $sha"
    echo "Argo CD: $status"
    kubectl -n devops16 get deploy,rs,pods,svc
    kubectl -n devops16 exec deploy/demo-web -- wget -qO- http://demo-web/
  } | tee proof/gitops-$stage.txt
  sleep 85
  python metrics.py | tee proof/metrics-$stage.txt
  python capture.py "$stage"
  if [[ "$stage" == before ]]; then
    echo '### Initial dashboard captured' >> "$GITHUB_STEP_SUMMARY"
    exit 0
  fi
done
{
 printf 'Git SHA до эксперимента: %s\n' "$sha"
 kubectl -n devops16 get deploy demo-web -o custom-columns=NAME:.metadata.name,DESIRED:.spec.replicas,READY:.status.readyReplicas
 kubectl -n devops16 scale deployment demo-web --replicas=1
 for n in {1..20}; do
  status="$(kubectl -n devops16 get deploy demo-web -o custom-columns=NAME:.metadata.name,DESIRED:.spec.replicas,READY:.status.readyReplicas --no-headers)"
  printf '%s %s\n' "$(date -u +%T)" "$status"
  if [[ "$status" =~ demo-web[[:space:]]+2[[:space:]]+2$ ]]; then break; fi
  sleep 3
 done
 [[ "$status" =~ demo-web[[:space:]]+2[[:space:]]+2$ ]]
 sleep 12
 observed="$(kubectl -n argocd get application exam-web -o jsonpath='{.status.sync.status} {.status.health.status} {.status.sync.revision}')"
 printf 'Итог Argo CD: %s\n' "$observed"
 [[ "$observed" == "Synced Healthy $sha" ]]
 kubectl -n devops16 get events --field-selector involvedObject.kind=Deployment,involvedObject.name=demo-web --sort-by=.lastTimestamp
} | tee proof/self-heal.txt
