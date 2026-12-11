#!/bin/sh -e

mkdir -p /etc/dovecot/conf.d

cat <<EOF >/etc/dovecot/conf.d/passdb-sql.conf
mysql maildb {
  host = ${DB_HOST}
  dbname = ${DB_NAME}
  user = ${DB_USER}
  password = ${DB_PASSWORD}
}

passdb sql {
  sql_driver = mysql
  query = SELECT password FROM mailbox WHERE username = '%{user}'
  default_password_scheme = ${DEFAULT_PASS_SCHEME:-SHA512-CRYPT}
}
EOF
chmod 600 /etc/dovecot/conf.d/passdb-sql.conf

if test -e /etc/letsencrypt/live/${DOMAIN}/fullchain.pem \
    -a -e /etc/letsencrypt/live/${DOMAIN}/privkey.pem; then
    cat <<EOF >/etc/dovecot/conf.d/10-ssl.conf
ssl = yes
ssl_server_cert_file = /etc/letsencrypt/live/${DOMAIN}/fullchain.pem
ssl_server_key_file = /etc/letsencrypt/live/${DOMAIN}/privkey.pem
ssl_server_prefer_ciphers = server
EOF
    echo "**** TLS configured for ${DOMAIN}"
fi

# The home of a mail user holds his personal Sieve scripts. It must not
# be the root of his maildir: when Dovecot creates a mailbox it walks
# that directory, takes the active script `.dovecot.sieve` for a mailbox
# of its own, fails on `stat(.dovecot.sieve/tmp)` with ENOTDIR and
# aborts the whole delivery with a temporary error. Postfix then defers
# the message and no rule of the script takes effect. Measured on
# 2026-10-28 against Dovecot 2.4.5 / Pigeonhole 2.4.5.
#
# The scripts move once into a home beside the mail, inside the same
# volume (`VOLUME /var/mail/domains`) and outside the mailbox namespace:
# the glob skips `.sieve` because it starts with a dot. `.dovecot.sieve`
# is a relative symlink into `sieve/`, so both names travel together and
# the link stays intact. A mailbox reached through a symlink is skipped:
# following it would move the scripts of the target into the home of the
# alias, and the target would lose every filter.
SIEVE_HOMES=/var/mail/domains/.sieve
for domain in /var/mail/domains/*; do
    if test -d "${domain}" -a ! -L "${domain}"; then
        for user in "${domain}"/*; do
            if test -d "${user}" -a ! -L "${user}"; then
                target="${SIEVE_HOMES}/${domain##*/}/${user##*/}"
                for name in sieve .dovecot.sieve .dovecot.sieve.log; do
                    if test \( -e "${user}/${name}" -o -L "${user}/${name}" \) \
                            -a ! -e "${target}/${name}"; then
                        mkdir -p "${target}"
                        chown 5000:5000 "${SIEVE_HOMES}" \
                              "${SIEVE_HOMES}/${domain##*/}" "${target}"
                        mv "${user}/${name}" "${target}/${name}"
                        echo "**** moved ${user}/${name} -> ${target}/${name}"
                    fi
                done
            fi
        done
    fi
done
mkdir -p "${SIEVE_HOMES}"
chown 5000:5000 "${SIEVE_HOMES}"

# PROXY_PROTOCOL=yes opens a PROXY port beside every client port, the port
# + 10000, that takes the client address from the PROXY header v1 or v2 of a
# HAProxy in PROXY_TRUSTED_NETWORKS; the client ports stay as they are. Both
# values land in the configuration, so anything else refuses the start.
case "${PROXY_PROTOCOL:=no}" in
    yes|no) ;;
    *)  echo "**** ERROR: invalid PROXY_PROTOCOL \"${PROXY_PROTOCOL}\" — refusing to start" >&2
        exit 1 ;;
esac
: "${PROXY_TRUSTED_NETWORKS:=10.0.0.0/8,172.16.0.0/12,192.168.0.0/16}"
case "${PROXY_TRUSTED_NETWORKS}" in
    *[!0-9A-Fa-f.:/,\ ]*)
        echo "**** ERROR: invalid PROXY_TRUSTED_NETWORKS \"${PROXY_TRUSTED_NETWORKS}\" — refusing to start" >&2
        exit 1 ;;
esac
if test "${PROXY_PROTOCOL}" = yes; then
    networks="$(echo "${PROXY_TRUSTED_NETWORKS}" | tr ',' ' ' | tr -s ' ')"
    cat <<EOF >/etc/dovecot/conf.d/10-proxy-protocol.conf
haproxy_trusted_networks = ${networks}

service imap-login {
  inet_listener imap_haproxy {
    port = 10143
    haproxy = yes
  }
  inet_listener imaps_haproxy {
    port = 10993
    ssl = yes
    haproxy = yes
  }
}

service pop3-login {
  inet_listener pop3_haproxy {
    port = 10110
    haproxy = yes
  }
  inet_listener pop3s_haproxy {
    port = 10995
    ssl = yes
    haproxy = yes
  }
}

service managesieve-login {
  inet_listener sieve_haproxy {
    port = 14190
    haproxy = yes
  }
}
EOF
    echo "**** PROXY protocol on 10110, 10143, 10993, 10995 and 14190, trusted from ${networks}"
else
    rm -f /etc/dovecot/conf.d/10-proxy-protocol.conf
fi

dovecot -F
