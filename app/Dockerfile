FROM nginxinc/nginx-unprivileged:alpine
COPY --chown=nginx:nginx *.html /usr/share/nginx/html/
USER nginx
EXPOSE 8080