# The site is built by Jekyll in CI (see .github/workflows/build.yml); this
# image only packages the generated _site directory.
FROM nginx:stable-alpine
COPY docker/nginx.conf /etc/nginx/nginx.conf
COPY _site/ /usr/share/nginx/html/
