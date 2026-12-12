# Image du site pour Scaleway Serverless Containers (port 8080, utilisateur non root).
# Construite par scripts/scaleway/deploy.sh depuis la racine du dépôt.
# Branche stable de nginx : docker build --pull reprend les correctifs à chaque déploiement.
FROM nginxinc/nginx-unprivileged:1.30-alpine

COPY deploy/site/default.conf /etc/nginx/conf.d/default.conf
COPY index.html robots.txt sitemap.xml llms.txt /usr/share/nginx/html/
COPY en/ /usr/share/nginx/html/en/
COPY img/ /usr/share/nginx/html/img/

EXPOSE 8080
