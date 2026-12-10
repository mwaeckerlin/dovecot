FROM mwaeckerlin/very-base as build
RUN $PKG_INSTALL dovecot dovecot-mysql dovecot-lmtpd dovecot-pop3d dovecot-pigeonhole-plugin
RUN addgroup -g 5000 login-user
RUN adduser -H -D -u 5000 -G login-user login-user
RUN mkdir -p /var/mail/domains
RUN chown login-user:login-user /var/mail/domains
ADD dovecot.conf /etc/dovecot/dovecot.conf
ADD local.conf /etc/dovecot/local.conf
ADD start.sh /start.sh
RUN ${PKG_REMOVE} apk-tools

FROM mwaeckerlin/scratch
COPY --from=build / /
ENV CONTAINERNAME "postfix"
ENV DB_USER       ""
ENV DB_PASSWORD   ""
ENV DB_HOST       ""
ENV DB_NAME       ""
ENV HOSTNAME      ""
ENV DOMAIN        ""
ENV LOCAL_DOMAINS ""
# PROXY_PROTOCOL=yes adds the PROXY listeners 10110, 10143, 10993, 10995
# and 14190 for a HAProxy in PROXY_TRUSTED_NETWORKS. They are not
# exposed, so `docker run -P` never publishes them (see README).
ENV PROXY_PROTOCOL "no"
ENV PROXY_TRUSTED_NETWORKS "10.0.0.0/8,172.16.0.0/12,192.168.0.0/16"
EXPOSE 143
EXPOSE 993
USER root
CMD /start.sh
VOLUME /var/mail/domains