FROM rehiy/webox:nginx-php8.5

LABEL version="1.5.0" \
      maintainer="wang@rehiy.com"

ARG TYPECHO_REF=e9f23304bf20c0c355ef1df9634d42148cbc53b5
LABEL org.opencontainers.image.revision=$TYPECHO_REF

ADD initfs /tmp
RUN TYPECHO_REF="$TYPECHO_REF" sh /tmp/deploy

ENTRYPOINT ["/sbin/init"]

EXPOSE 80 443
