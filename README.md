# Dovecot

**Read and filter MailService mail through IMAP, POP3 and ManageSieve.**

This image runs Dovecot with the PostfixAdmin account database and the MailService mailbox layout. It provides encrypted client access, Sieve filters, optional mailbox quotas and Rspamd training when a user moves messages into or out of Junk.

## Administration

Set your domain in the `DOMAIN` variable and provide the Let's Encrypt certificate at `/etc/letsencrypt/live/$DOMAIN/` (fullchain.pem + privkey.pem) so TLS is configured. With a cert present, dovecot serves IMAPS (993), POP3S (995) and STARTTLS on the plain ports.

### Runtime

The image is headless: a small compiled `init` binary writes the runtime configuration (SQL passdb, TLS, auth policy, spam delivery sieve) into `/etc/dovecot/conf.d/` from the environment and execs the dovecot daemon — no shell, no busybox, no package manager in the shipped image. The Bayes autotrainer wrappers (`report-spam` / `report-ham`, invoked by the IMAPSieve learn scripts) are one static binary that execs `rspamc`. `init --healthcheck` TCP-probes the IMAP listener on 127.0.0.1:143 and can be wired as a Docker healthcheck:

```yaml
healthcheck:
  test: ["CMD", "/usr/bin/init", "--healthcheck"]
```

### Ports

| Port  | Protocol            | With `PROXY_PROTOCOL=yes` also |
|-------|---------------------|--------------------------------|
| 110   | POP3 with STARTTLS  | 10110                          |
| 143   | IMAP with STARTTLS  | 10143                          |
| 993   | IMAPS               | 10993                          |
| 995   | POP3S               | 10995                          |
| 4190  | ManageSieve         | 14190                          |
| 24    | LMTP, internal      | —                              |
| 12345 | SASL for postfix, internal | —                       |

### PROXY protocol

In Docker Swarm the ingress network replaces the address of every client with an address of its own, so dovecot would log, limit and check every connection as coming from `10.0.0.x`. A HAProxy in front of dovecot keeps the address: it forwards each client port as TCP to the port + 10000 and opens the connection with a PROXY protocol header, version 1 or 2, that names the client.

With `PROXY_PROTOCOL=yes` dovecot opens the five PROXY ports from the table above beside the client ports. A PROXY port accepts a connection only with a PROXY header and only from an address in `PROXY_TRUSTED_NETWORKS`, then takes the client address from the header. A connection without header, or from another address, is closed without a greeting. The client ports stay as they are, without PROXY, for the containers that connect to dovecot directly, such as the webmail.

```yaml
services:
  dovecot:
    image: mwaeckerlin/dovecot
    environment:
      PROXY_PROTOCOL: "yes"
      PROXY_TRUSTED_NETWORKS: "10.0.1.0/24"
```

The HAProxy then forwards with `send-proxy-v2`, for example `server dovecot dovecot:10993 send-proxy-v2` for IMAPS. TLS stays end to end between the mail client and dovecot.

### Authentication

`DOVECOT_ALLOW_CLEARTEXT` (default **`no`**) controls whether cleartext login mechanisms (PLAIN/LOGIN) may be used on an **unencrypted** connection:

- `no` (default): cleartext auth is offered **only over TLS**. A client must use IMAPS/POP3S or issue STARTTLS before authenticating, so a password is never sent in the clear. This requires a TLS certificate to be present — without a cert *and* without softening this setting there is no usable auth at all, which is the intended secure default.
- `yes`: allow cleartext logins on unencrypted connections. Soften to this **only deliberately** (e.g. a trusted, isolated network without certificates).

### Environment variables

| Variable                  | Default          | Description                                                      |
|---------------------------|------------------|------------------------------------------------------------------|
| `DOMAIN`                  | —                | Mail domain; also the Let's Encrypt cert directory name.         |
| `DB_HOST` / `DB_NAME` / `DB_USER` / `DB_PASSWORD` | — | PostfixAdmin database connection for the passdb.                 |
| `DB_PORT`                 | — (MySQL default `3306`) | Port of the PostfixAdmin database.                        |
| `DB_SSL`                  | — (dovecot default) | `no` connects to a database without TLS (MariaDB older than 11 answers «SSL is required, but the server does not support it» otherwise), `yes` requests TLS. Written as `ssl` into the `mysql` block of the SQL passdb. |
| `DOVECOT_MAX_USERIP_CONNECTIONS` | `1000`    | Simultaneous connections of one user from one IP address (`mail_max_userip_connections`). |
| `DOVECOT_SIEVE_MAX_USERIP_CONNECTIONS` | `100` | The same limit for ManageSieve.                                 |
| `SIEVE_MAX_SCRIPT_SIZE`   | `500M`           | Largest Sieve script a user may upload.                          |
| `DOVECOT_QUOTA`           | `no`             | `yes` enforces the per-mailbox quota from PostfixAdmin.          |
| `DEFAULT_PASS_SCHEME`     | `SHA512-CRYPT`   | Password scheme dovecot expects in the `mailbox.password` column (matches PostfixAdmin's `php_crypt`). |
| `DOVECOT_ALLOW_CLEARTEXT` | `no`             | Allow cleartext auth on unencrypted connections. See above.      |
| `RSPAMD_HOST` / `RSPAMD_CTL_PORT` | `rspamd` / `11334` | Rspamd controller the IMAPSieve Bayes autotrainer pipes to (`rspamc learn_spam/learn_ham`). |
| `SPAM_DELIVERY_MODE`      | `reject`         | `reject` / `mark` / `folder` — how spam-tagged mail is delivered (see mailservice README). |
| `SIEVE_ADMIN_SCRIPT`      | —                | A Sieve script of the operator that runs before every user script and that the webmail cannot overwrite (`sieve_script admin-before`, `type = before`). It may route and file, never `reject`: a reject at delivery answers the sender address of the envelope, which unwanted mail forges, so a rule that refuses belongs in postfix. A script that does not compile stops the start. |
| `PROXY_PROTOCOL`          | `no`             | `yes` opens the PROXY ports 10110, 10143, 10993, 10995 and 14190 beside the client ports, see [PROXY protocol](#proxy-protocol). |
| `PROXY_TRUSTED_NETWORKS`  | `10.0.0.0/8,172.16.0.0/12,192.168.0.0/16` | Comma-separated IPv4 or IPv6 addresses and CIDR networks from which a PROXY port accepts a header (`haproxy_trusted_networks`). The default covers the private networks Docker and Docker Swarm take their addresses from. |
| `DOVECOT_DEBUG_AUTH`      | `no`             | Diagnostics override: `yes` enables verbose auth debug logging (`log_debug = category=auth`). Never a production default — debug lines expose per-login details to every log reader. |

### Security trade-offs

- **Container runs as root:** the dovecot master process needs root to bind its service listeners and to spawn per-login workers; every IMAP/POP3 session, sieve execution and mail delivery then runs as the unprivileged mail user (uid/gid 5000). This deviates from the image family's non-root default deliberately.
- **Internal listeners without authentication:** LMTP (port 24) and the SASL socket for postfix (port 12345) trust the docker network they are attached to. Never publish these ports; only attach services to the shared networks that genuinely need them.
- **A PROXY port believes the client address in the header.** Whoever reaches a PROXY port from an address in `PROXY_TRUSTED_NETWORKS` can claim any client address, and with it pass the per-address connection limit and appear as another client in the log. The default list trusts every private network, because the address the HAProxy gets in an overlay network is only known after the deployment. So the PROXY ports stay unpublished: no `ports:` entry and no ingress for them, only the HAProxy reaches them in the overlay network. The image does not `EXPOSE` them, so `docker run -P` does not publish them either. A deployment that knows the network of the HAProxy sets `PROXY_TRUSTED_NETWORKS` to exactly that network.
- **Auth debug logging** is off by default (`DOVECOT_DEBUG_AUTH=no`), see the environment table above.

## Development

```bash
npm run build
npm test
```

The tests check the image, configuration validation, environment overrides and the PROXY ports (`npm run test:proxy`, which needs `python3` and `openssl` on the test host). The [MailService suite](https://github.com/mwaeckerlin/mailservice) tests actual delivery, client authentication, quotas and filters with the other stack components.
