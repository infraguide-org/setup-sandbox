#!/usr/bin/env bash
# Source: https://github.com/infraguide-org/setup-sandbox
# Copyright (c) 2026 infraguide.org, MIT License

set -e

HARBOR_USER="admin"
HARBOR_PASS="Harbor12345"
HARBOR_VERSION="2.10.0"
HARBOR_DATA_PATH="/var/lib/docker/volumes/data/_data/"
##############################################################################

docker volume create data

# Download
wget https://github.com/goharbor/harbor/releases/download/v${HARBOR_VERSION}/harbor-online-installer-v${HARBOR_VERSION}.tgz
tar xzvf harbor-online-installer-v${HARBOR_VERSION}.tgz

# Configure
cd harbor
cp harbor.yml.tmpl harbor.yml

# set admin password
sed -e "s/^harbor_admin_password:.*/harbor_admin_password: $HARBOR_PASS/" -i harbor.yml
# change default data path
sed -e "s#^data_volume:.*#data_volume: $HARBOR_DATA_PATH#" -i harbor.yml
# change the hostname
sed -e "s/^hostname:.*/hostname: registry.lab.nfgd.net/"   -i harbor.yml
# switch off https
sed '/^https:/,/private_key:/ s/^/#/'                      -i harbor.yml

# Install
./install.sh </dev/null

##############################################################################
for i in $(seq 1 60); do
  code=$(curl -s -o /dev/null -w '%{http_code}' http://localhost/api/v2.0/ping)
  [ "$code" = 200 ] && break
  echo "waiting for Harbor ($i/60): HTTP $code"; sleep 5
done

if [ ! "$code" = 200 ]
then
  echo "Harbor not ready after 5 min" >&2
  exit 1
fi

##############################################################################
# Setup Proxy Repository

# quay
curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/registries" \
 -H "Content-Type: application/json" \
 -d '{
   "name": "quay-upstream",
   "type": "quay",
   "url": "https://quay.io"
 }'

curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/projects" \
 -H "Content-Type: application/json" \
 -d '{
   "project_name": "quay",
   "public": true,
   "metadata": {
     "public": "true",
     "proxy_cache": "true"
   },
   "registry_id": 1
 }'

# dockerhub
curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/registries" \
 -H "Content-Type: application/json" \
 -d '{
   "name": "dockerhub-upstream",
   "type": "docker-registry",
   "url": "https://registry-1.docker.io"
 }'

curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/projects" \
 -H "Content-Type: application/json" \
 -d '{
   "project_name": "dockerhub",
   "public": true,
   "metadata": {
     "public": "true",
     "proxy_cache": "true"
   },
   "registry_id": 2
 }'

# osism
curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/registries" \
 -H "Content-Type: application/json" \
 -d '{
   "name": "osism-upstream",
   "type": "harbor",
   "url": "https://registry.osism.tech"
 }'

curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/projects" \
 -H "Content-Type: application/json" \
 -d '{
   "project_name": "osism",
   "public": true,
   "metadata": {
     "public": "true",
     "proxy_cache": "true"
   },
   "registry_id": 3
 }'

# gcr
curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/registries" \
 -H "Content-Type: application/json" \
 -d '{
   "name": "gcr-upstream",
   "type": "docker-registry",
   "url": "https://gcr.io"
 }'

curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/projects" \
 -H "Content-Type: application/json" \
 -d '{
   "project_name": "gcr",
   "public": true,
   "metadata": {
     "public": "true",
     "proxy_cache": "true"
   },
   "registry_id": 4
 }'

# ghcr
curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/registries" \
 -H "Content-Type: application/json" \
 -d '{
   "name": "ghcr-upstream",
   "type": "github-ghcr",
   "url": "https://ghcr.io"
 }'

curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/projects" \
 -H "Content-Type: application/json" \
 -d '{
   "project_name": "ghcr",
   "public": true,
   "metadata": {
     "public": "true",
     "proxy_cache": "true"
   },
   "registry_id": 5
 }'

# redhat-access
curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/registries" \
 -H "Content-Type: application/json" \
 -d '{
   "name": "redhat-access",
   "type": "docker-registry",
   "url": "https://registry.access.redhat.com"
 }'

curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/projects" \
 -H "Content-Type: application/json" \
 -d '{
   "project_name": "redhat-access",
   "public": true,
   "metadata": {
     "public": "true",
     "proxy_cache": "true"
   },
   "registry_id": 6
 }'

# redhat-registry
curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/registries" \
 -H "Content-Type: application/json" \
 -d '{
   "name": "redhat-registry",
   "type": "docker-registry",
   "url": "https://registry.redhat.io"
 }'

curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/projects" \
 -H "Content-Type: application/json" \
 -d '{
   "project_name": "redhat-registry",
   "public": true,
   "metadata": {
     "public": "true",
     "proxy_cache": "true"
   },
   "registry_id": 7
 }'

# gitlab
curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/registries" \
 -H "Content-Type: application/json" \
 -d '{
   "name": "gitlab-upstream",
   "type": "docker-registry",
   "url": "https://registry.gitlab.com"
 }'

curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/projects" \
 -H "Content-Type: application/json" \
 -d '{
   "project_name": "gitlab",
   "public": true,
   "metadata": {
     "public": "true",
     "proxy_cache": "true"
   },
   "registry_id": 8
 }'

# k8s
curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/registries" \
 -H "Content-Type: application/json" \
 -d '{
   "name": "k8s-upstream",
   "type": "docker-registry",
   "url": "https://registry.k8s.io"
 }'

curl -sS -u "$HARBOR_USER:$HARBOR_PASS" -X POST "http://localhost/api/v2.0/projects" \
 -H "Content-Type: application/json" \
 -d '{
   "project_name": "k8s",
   "public": true,
   "metadata": {
     "public": "true",
     "proxy_cache": "true"
   },
   "registry_id": 9
 }'
