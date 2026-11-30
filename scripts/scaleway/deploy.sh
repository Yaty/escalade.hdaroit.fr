#!/usr/bin/env bash
# Déploie escalade.hdaroit.fr sur Scaleway (image nginx, Serverless Container).
# Crée au premier passage ce qui manque (registre, namespace, conteneur) ; ensuite, idempotent.
#
#   scripts/scaleway/deploy.sh
#
# Modèle repris de Vercorde (/home/hugo/dev/vercorde/scripts/scaleway).
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck disable=SC1091
. "$repo/deploy/scaleway/config.env"

die() { echo "Erreur : $*" >&2; exit 1; }
step() { printf '\n== %s\n' "$*"; }
s() { scw -p "$SCW_PROFILE" -o json "$@" region="$SCW_REGION"; }

for bin in scw jq docker curl git; do command -v "$bin" >/dev/null || die "$bin introuvable"; done
[[ "$SCW_PROJECT_ID" =~ ^[0-9a-f-]{36}$ ]] || die "SCW_PROJECT_ID invalide"
p="$(scw -p "$SCW_PROFILE" config get default-project-id 2>/dev/null || true)"
[ "$p" = "$SCW_PROJECT_ID" ] || die "le profil scw « $SCW_PROFILE » vise « ${p:-aucun} », pas $SCW_PROJECT_ID"

wait_ready() {
  local id="$1" status i
  for i in $(seq 1 60); do
    status="$(s container container get "$id" | jq -r .status)"
    case "$status" in
      ready) return 0 ;;
      error) die "conteneur $id en erreur (console Scaleway, journaux Cockpit)" ;;
    esac
    sleep 5
  done
  die "conteneur $id pas prêt après 5 min (statut : $status)"
}

step "Registre $REGISTRY_NAMESPACE"
rns="$(s registry namespace list project-id="$SCW_PROJECT_ID" name="$REGISTRY_NAMESPACE" | jq -r --arg n "$REGISTRY_NAMESPACE" '[.[] | select(.name == $n)][0].id // empty')"
if [ -z "$rns" ]; then
  s registry namespace create project-id="$SCW_PROJECT_ID" name="$REGISTRY_NAMESPACE" is-public=false >/dev/null
  echo "créé (privé)"
else
  echo "présent"
fi

step "Image du site"
tag="$(git -C "$repo" rev-parse --short=12 HEAD)"
git -C "$repo" diff --quiet HEAD -- && [ -z "$(git -C "$repo" ls-files --others --exclude-standard -- index.html img robots.txt sitemap.xml deploy)" ] \
  || tag="$tag-modifs-$(date +%Y%m%d%H%M%S)"
image="rg.$SCW_REGION.scw.cloud/$REGISTRY_NAMESPACE/site:$tag"
scw -p "$SCW_PROFILE" registry login region="$SCW_REGION" >/dev/null 2>&1
docker build -q --pull --platform linux/amd64 -f "$repo/deploy/site/Dockerfile" -t "$image" "$repo" >/dev/null
docker push -q "$image" >/dev/null
echo "$image"

step "Conteneur $CONTAINER_NAMESPACE/$CONTAINER_NAME"
cns="$(s container namespace list project-id="$SCW_PROJECT_ID" name="$CONTAINER_NAMESPACE" | jq -r --arg n "$CONTAINER_NAMESPACE" '[.[] | select(.name == $n)][0].id // empty')"
if [ -z "$cns" ]; then
  cns="$(s container namespace create project-id="$SCW_PROJECT_ID" name="$CONTAINER_NAMESPACE" | jq -r .id)"
  echo "namespace créé"
fi
cid="$(s container container list namespace-id="$cns" name="$CONTAINER_NAME" | jq -r --arg n "$CONTAINER_NAME" '[.[] | select(.name == $n)][0].id // empty')"
settings=(
  image="$image"
  min-scale="$CONTAINER_MIN_SCALE" max-scale="$CONTAINER_MAX_SCALE"
  mvcpu-limit="$CONTAINER_MVCPU" memory-limit-bytes="$(awk -v m="$CONTAINER_MEMORY_MB" 'BEGIN { printf "%.3fGB", m / 1000 }')"  # Go décimaux (min. 0.128GB)
)
if [ -z "$cid" ]; then
  cid="$(s container container create namespace-id="$cns" name="$CONTAINER_NAME" "${settings[@]}" \
    port=8080 privacy=public https-connections-only=true | jq -r .id)"
  echo "créé"
else
  s container container update "$cid" "${settings[@]}" >/dev/null
  echo "mis à jour"
fi
wait_ready "$cid"
cdomain="$(s container container get "$cid" | jq -r '.public_endpoint // .domain_name' | sed 's#^https://##')"

step "Vérifications"
for path in / /robots.txt /sitemap.xml /img/cover.webp; do
  code="$(curl -s -o /dev/null -w '%{http_code}' "https://$cdomain$path")"
  [ "$code" = 200 ] || die "$path : HTTP $code"
done
code="$(curl -s -o /dev/null -w '%{http_code}' "https://$cdomain/inexistant")"
[ "$code" = 404 ] || die "page inexistante : HTTP $code (404 attendu)"
echo "pages 200, 404 correcte"
echo
echo "Site : https://$cdomain"
