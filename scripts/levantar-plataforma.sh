#!/usr/bin/env bash
# levantar-plataforma.sh — Minikube + OpenTofu (Ollama, namespaces, secretos, Argo CD). Argo CD despliega la app.
set -euo pipefail
RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
TOFU="$RAIZ/plataforma/opentofu"

docker info >/dev/null || { echo "Docker no responde"; exit 1; }
minikube status >/dev/null 2>&1 || minikube start
kubectl config use-context minikube >/dev/null

# Asegura que CoreDNS resuelva host.minikube.internal hacia el host (Mac, Linux o Windows) para llegar a Ollama.
HOST_IP="$(docker exec minikube awk '/host\.minikube\.internal/ {print $1; exit}' /etc/hosts 2>/dev/null | tr -d '\r' || true)"
if [ -n "$HOST_IP" ]; then
  COREFILE="$(kubectl get configmap coredns -n kube-system -o go-template='{{.data.Corefile}}')"
  if ! printf '%s\n' "$COREFILE" | grep -qF "$HOST_IP host.minikube.internal"; then
    TMP_PATCH="$(mktemp)"
    {
      echo "data:"
      echo "  Corefile: |"
      printf '%s\n' "$COREFILE" | awk -v ip="$HOST_IP" '
        /^[[:space:]]*hosts[[:space:]]*\{/ { en_hosts=1; bloque="    " $0 ORS; next }
        en_hosts {
          bloque = bloque "    " $0 ORS
          if ($0 ~ /\}/) {
            en_hosts=0
            if (bloque !~ /host\.minikube\.internal/) printf "%s", bloque
          }
          next
        }
        /^[[:space:]]*ready[[:space:]]*$/ {
          print "    " $0
          print "        hosts {"
          print "           " ip " host.minikube.internal"
          print "           fallthrough"
          print "        }"
          next
        }
        { print "    " $0 }
      '
    } > "$TMP_PATCH"
    kubectl patch configmap coredns -n kube-system --patch-file "$TMP_PATCH" >/dev/null
    rm -f "$TMP_PATCH"
    kubectl rollout restart deployment/coredns -n kube-system >/dev/null
    kubectl rollout status deployment/coredns -n kube-system --timeout=60s >/dev/null
  fi
fi

if [ ! -f "$TOFU/terraform.tfvars" ]; then
  cp "$TOFU/terraform.tfvars.ejemplo" "$TOFU/terraform.tfvars"
  echo "Se creó plataforma/opentofu/terraform.tfvars: cambia las claves y pon docker_host = \"unix:///var/run/docker.sock\" (Mac y Linux), y repite."
  exit 1
fi

cd "$TOFU"
tofu init -upgrade
tofu validate
tofu apply -auto-approve
tofu output
kubectl get applications -n argocd
echo "Modelos de IA descargándose: docker logs -f barberforge-ollama-modelos"
